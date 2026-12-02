// SPDX-License-Identifier: GPL-2.0-or-later
module main

import encoding.binary
import os
import time

#include <fcntl.h>
#include <errno.h>
#include <linux/rtnetlink.h>
#include <poll.h>
#include <sys/ioctl.h>
#include <sys/reboot.h>
#include <sys/socket.h>

fn C.socket(domain int, kind int, protocol int) int
fn C.send(fd int, data voidptr, length uint, flags int) int
fn C.sendto(fd int, data voidptr, length uint, flags int, address voidptr, address_length u32) int
fn C.recv(fd int, data voidptr, length uint, flags int) int
fn C.poll(fds voidptr, count u64, timeout int) int
fn C.reboot(command int) int

const console_path = $if arm64 { '/dev/console' } $else { '/dev/com1' }
const resolver = '# Vinix static resolver v1\nnameserver 192.0.2.53\noptions attempts:2 timeout:2\n'
const automatic = '/etc/.vinix-dhcp-resolv.conf'

struct C.pollfd {
mut:
	fd      i32
	events  i16
	revents i16
}

fn receive(fd int, size int) ![]u8 {
	mut waiting := C.pollfd{ fd: i32(fd), events: i16(C.POLLIN) }
	if C.poll(&waiting, 1, 1000) != 1 { return error('receive timed out') }
	mut reply := []u8{len: size}
	count := C.recv(fd, reply.data, uint(size), 0)
	if count <= 0 || count == size { return error('empty or truncated receive') }
	return reply[..int(count)]
}

fn netlink(request_type u16, family u8) ![][]u8 {
	fd := C.socket(C.AF_NETLINK, C.SOCK_RAW, C.NETLINK_ROUTE)
	if fd < 0 { return error('netlink socket') }
	defer { C.close(fd) }
	mut request := []u8{len: 28}
	binary.little_endian_put_u32_at(mut request, u32(request.len), 0)
	binary.little_endian_put_u16_at(mut request, request_type, 4)
	binary.little_endian_put_u16_at(mut request, u16(C.NLM_F_REQUEST | C.NLM_F_DUMP), 6)
	request[16] = family
	if C.send(fd, request.data, uint(request.len), 0) != request.len {
		return error('netlink request')
	}
	mut messages := [][]u8{}
	for _ in 0 .. 10 {
		reply := receive(fd, 4096)!
		mut offset := 0
		for offset + 16 <= reply.len {
			length := int(binary.little_endian_u32_at(reply, offset))
			if length < 16 || offset + length > reply.len {
				return error('bad netlink message length')
			}
			kind := binary.little_endian_u16_at(reply, offset + 4)
			if kind == u16(C.NLMSG_DONE) { return messages }
			if kind != request_type - 2 { return error('unexpected netlink message ${kind}') }
			messages << reply[offset + 16..offset + length]
			offset += (length + 3) & ~3
		}
	}
	return error('netlink dump did not finish')
}

fn attribute(message []u8, start int, kind u16) []u8 {
	mut offset := start
	for offset + 4 <= message.len {
		length := int(binary.little_endian_u16_at(message, offset))
		if length < 4 || offset + length > message.len { break }
		if binary.little_endian_u16_at(message, offset + 2) == kind {
			return message[offset + 4..offset + length]
		}
		offset += (length + 3) & ~3
	}
	return []u8{}
}

fn tftp() ! {
	fd := C.socket(C.AF_INET, C.SOCK_DGRAM, 0)
	if fd < 0 { return error('TFTP socket') }
	defer { C.close(fd) }
	// 10.0.2.18 is outside the static profile's /28 subnet. The stack must
	// reach the TFTP server through the configured gateway, 10.0.2.3.
	address := [u8(C.AF_INET), 0, 0, 69, 10, 0, 2, 18, 0, 0, 0, 0, 0, 0, 0, 0]!
	request := '\x00\x01ipv4-probe\x00octet\x00'
	if C.sendto(fd, request.str, uint(request.len), 0, &address[0], 16) != request.len {
		return error('could not send TFTP request')
	}
	reply := receive(fd, 512)!
	if reply.bytestr() != '\x00\x03\x00\x01ipv4-profile-okay' {
		return error('unexpected TFTP reply ${reply}')
	}
}

fn check_profile(expected []u8, prefix u8, gateway []u8, protocol u8) ! {
	mut external := 0
	mut v6 := false
	for message in netlink(u16(C.RTM_GETADDR), 0)! {
		if message.len < 8 { return error('short address message') }
		if binary.little_endian_u32_at(message, 4) != 2 { continue }
		if message[0] == u8(C.AF_INET6) {
			ip := attribute(message, 8, u16(C.IFA_ADDRESS))
			if ip.len == 16 && ip[0] == 0xfe && ip[1] == 0x80 { v6 = true }
		}
		if message[0] != u8(C.AF_INET) { continue }
		ip := attribute(message, 8, u16(C.IFA_LOCAL))
		if ip != expected || message[1] != prefix || message[2] & 0x80 != if protocol == 4 {
			u8(0x80)
		} else {
			u8(0)
		} {
			return error('unexpected external IPv4 address, prefix, or flags: ${message}')
		}
		external++
	}
	if !v6 || external != if expected.len == 0 { 0 } else { 1 } {
		return error('unexpected address count (IPv4 ${external}, link-local IPv6 ${v6})')
	}
	mut defaults := 0
	mut connected := 0
	mut network := []u8{len: 4}
	if expected.len == 4 {
		mask := ~u32(0) << (32 - prefix)
		binary.big_endian_put_u32_at(mut network, binary.big_endian_u32_at(expected, 0) & mask, 0)
	}
	for route in netlink(u16(C.RTM_GETROUTE), u8(C.AF_INET))! {
		if route.len < 12 || route[0] != u8(C.AF_INET) || route[4] != 254
			|| attribute(route, 12, u16(C.RTA_OIF)) != [u8(2), 0, 0, 0] {
			return error('unexpected IPv4 route ${route}')
		}
		if route[1] == 0 && route[5] == protocol && attribute(route, 12, u16(C.RTA_GATEWAY)) == gateway {
			defaults++
		} else if route[1] == prefix && route[5] == 2
			&& attribute(route, 12, u16(C.RTA_DST)) == network
			&& attribute(route, 12, u16(C.RTA_PREFSRC)) == expected {
			connected++
		} else {
			return error('unexpected IPv4 route attributes ${route}')
		}
	}
	count := if expected.len == 0 { 0 } else { 1 }
	if defaults != count || connected != count {
		return error('unexpected route count (default ${defaults}, connected ${connected})')
	}
}

fn change_live_profile(fd int, address u32, mask u32, gateway u32) ! {
	mut wire := []u8{len: 72}
	if C.ioctl(fd, u64(0x89f0), wire.data) != 0 { return error('cannot snapshot the live profile') }
	binary.little_endian_put_u32_at(mut wire, address, 56)
	binary.little_endian_put_u32_at(mut wire, mask, 60)
	binary.little_endian_put_u32_at(mut wire, gateway, 64)
	if C.ioctl(fd, u64(0x89f2), wire.data) != 0 { return error('cannot apply the live profile') }
}

fn qualify(name string) ! {
	if name == 'duplicate' {
		// Allow time for a DHCP server to respond if the conflicting boot
		// options accidentally fell back to an automatic lease.
		time.sleep(4 * time.second)
		check_profile([], 0, [], 0)!
		if _ := tftp() { return error('invalid profile allowed external IPv4 traffic') }
	} else {
		deadline := time.ticks() + 15000
		for {
			tftp() or {
				if time.ticks() >= deadline { return err }
				time.sleep(200 * time.millisecond)
				continue
			}
			break
		}
		if name == 'static' {
			check_profile([u8(10), 0, 2, 6], 28, [u8(10), 0, 2, 3], 4)!
		} else {
			check_profile([u8(10), 0, 2, 20], 24, [u8(10), 0, 2, 18], 16)!
			for !os.is_file(automatic) && time.ticks() < deadline {
				time.sleep(200 * time.millisecond)
			}
			if !os.read_file(automatic)!.contains('nameserver 10.0.2.3') {
				return error('missing DHCP resolver')
			}
		}
	}
	if name != 'default-dhcp' && os.exists(automatic) {
		return error('unexpected DHCP resolver publication')
	}
	fd := C.socket(C.AF_INET, C.SOCK_DGRAM, 0)
	if fd < 0 { return error('cannot open the gateway control socket') }
	defer { C.close(fd) }
	mut gateway := [56]u8{}
	available := C.ioctl(fd, u64(0x89f0), &gateway[0])
	if (name == 'static' && available != 0) || (name != 'static' && (available == 0 || C.errno != C.EOPNOTSUPP)) {
		return error('live gateway control did not enforce the static profile boundary')
	}
	if name == 'static' {
		change_live_profile(fd, 0x1602000a, 0xf8ffffff, 0x1202000a)!
		check_profile([u8(10), 0, 2, 22], 29, [u8(10), 0, 2, 18], 4)!
		tftp()!
		change_live_profile(fd, 0x0602000a, 0xf0ffffff, 0x0302000a)!
		check_profile([u8(10), 0, 2, 6], 28, [u8(10), 0, 2, 3], 4)!
		tftp()!
		serial('HWTEST RTNETLINK LIVE PROFILE PASS')
	} else {
		mut request := [72]u8{}
		if C.ioctl(fd, u64(0x89f2), &request[0]) == 0 || C.errno != C.EOPNOTSUPP {
			return error('live profile update did not enforce the static profile boundary')
		}
	}
	if os.read_file('/etc/resolv.conf')! != resolver { return error('static resolver was changed') }
	check_boot_log(name)!
}

fn check_boot_log(name string) ! {
	mut file := os.open('/proc/bootlog')!
	defer { file.close() }
	mut bytes := []u8{len: 256 * 1024}
	mut count := 0
	for count < bytes.len {
		read := file.read(mut bytes[count..]) or { break }
		if read == 0 { break }
		count += read
	}
	log := bytes[..count].bytestr()
	expected := match name {
		'static' { 'net: static IPv4 10.0.2.6' }
		'default-dhcp' { 'net: DHCP lease 10.0.2.20' }
		'duplicate' { 'net: rejected invalid or duplicate vinix.ipv4 option' }
		else { return error('unknown fixture scenario ${name}') }
	}
	if (name != 'default-dhcp' && log.contains('net: DHCP lease'))
		|| (name != 'static' && log.contains('net: static IPv4')) {
		return error('unexpected external IPv4 assignment in boot log')
	}
	for line in log.split_into_lines() {
		if line.contains(expected) {
			serial('HWTEST LOG ${line}')
			return
		}
	}
	return error('missing boot log record ${expected}')
}

fn serial(line string) {
	fd := C.open(&char(console_path.str), C.O_WRONLY)
	if fd < 0 {
		println(line)
		return
	}
	text := line + '\n'
	C.write(fd, text.str, uint(text.len))
	C.close(fd)
}

fn main() {
	name := (os.read_file('/etc/hwtest-scenario') or { '' }).trim_space()
	serial('HWTEST START ${name}')
	qualify(name) or {
		serial('HWTEST FAIL ${name}: ${err.msg()}')
		C.reboot(0x4321fedc)
		exit(1)
	}
	serial('HWTEST PASS ${name}')
	C.reboot(0x4321fedc)
	for { time.sleep(time.second) }
}
