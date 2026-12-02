// SPDX-License-Identifier: GPL-2.0-or-later
module main

import os
import time

#include <arpa/inet.h>
#include <errno.h>
#include <fcntl.h>
#include <netinet/in.h>
#include <sys/reboot.h>
#include <sys/socket.h>
#include <sys/wait.h>
#include <unistd.h>

const control = '/proc/sys/kernel/vinix_livepatch'
const boot_id_file = '/proc/sys/kernel/random/boot_id'
const console_path = $if arm64 { '/dev/console' } $else { '/dev/com1' }

fn C.open(&char, int, ...int) int
fn C.write(int, voidptr, u64) i64
fn C.close(int) int
fn C.socket(int, int, int) int
fn C.connect(int, voidptr, u32) int
fn C.send(int, voidptr, u64, int) i64
fn C.recv(int, voidptr, u64, int) i64
fn C.inet_pton(int, &char, voidptr) int
fn C.htonl(u32) u32
fn C.fork() int
fn C.setgid(u32) int
fn C.setuid(u32) int
fn C.waitpid(int, &int, int) int
fn C._exit(int)
fn C.reboot(int) int

struct C.in_addr {
	s_addr u32
}

struct C.in6_addr {}

struct C.sockaddr_in {
mut:
	sin_family u16
	sin_addr   C.in_addr
}

struct C.sockaddr_in6 {
mut:
	sin6_family u16
	sin6_addr   C.in6_addr
}

fn check(ok bool, message string) ! {
	if !ok { return error('${message} (errno ${C.errno})') }
}

fn status(generation int, active int, rollback int) ! {
	expected := 'icmp-echo/v1 generation=${generation} active=${active} rollback=${rollback}\n'
	actual := os.read_file(control)!
	check(actual == expected, 'expected ${expected.trim_space()}, got ${actual.trim_space()}')!
}

fn update(text string, expected_error int) ! {
	fd := unsafe { C.open(&char(control.str), C.O_WRONLY | C.O_TRUNC) }
	check(fd >= 0, 'open live-patch control')!
	defer { C.close(fd) }
	result := C.write(fd, text.str, u64(text.len))
	actual_error := C.errno
	check(if expected_error == 0 {
		result == text.len
	} else {
		result < 0 && actual_error == expected_error
	},
		'write ${text.trim_space()}')!
}

fn check_inherited_writer() ! {
	fd := unsafe { C.open(&char(control.str), C.O_WRONLY) }
	check(fd >= 0, 'open control before fork')!
	defer { C.close(fd) }
	child := C.fork()
	check(child >= 0, 'fork ordinary writer')!
	if child == 0 {
		text := 'icmp-echo/v1 0 0\n'
		if C.setgid(1000) != 0 || C.setuid(1000) != 0 { C._exit(1) }
		result := C.write(fd, text.str, u64(text.len))
		C._exit(if result < 0 && C.errno == C.EPERM { 0 } else { 2 })
	}
	mut exit_status := 0
	check(C.waitpid(child, &exit_status, 0) == child && exit_status == 0,
		'ordinary process must be refused even with an inherited open descriptor')!
}

fn echo_socket(ipv6 bool) !int {
	family := if ipv6 { C.AF_INET6 } else { C.AF_INET }
	protocol := if ipv6 { C.IPPROTO_ICMPV6 } else { C.IPPROTO_ICMP }
	fd := C.socket(family, C.SOCK_DGRAM | C.SOCK_NONBLOCK, protocol)
	check(fd >= 0, 'open echo socket')!
	if ipv6 {
		mut address := C.sockaddr_in6{ sin6_family: u16(family) }
		check(C.inet_pton(family, c'::1', &address.sin6_addr) == 1, 'parse IPv6 loopback')!
		check(C.connect(fd, voidptr(&address), sizeof(C.sockaddr_in6)) == 0, 'connect IPv6 echo')!
	} else {
		address := C.sockaddr_in{ sin_family: u16(family), sin_addr: C.in_addr{ s_addr: C.htonl(0x7f000001) } }
		check(C.connect(fd, voidptr(&address), sizeof(C.sockaddr_in)) == 0, 'connect IPv4 echo')!
	}
	return fd
}

fn probe(fd int, ipv6 bool, length int, allowed bool) ! {
	mut packet := [16]u8{}
	packet[0] = if ipv6 { u8(128) } else { u8(8) }
	sent := unsafe { C.send(fd, &packet[0], u64(length), 0) }
	if !allowed {
		check(sent < 0 && C.errno == C.EPERM, 'live patch rejects the packet')!
		return
	}
	check(sent == length, 'send echo packet')!
	for _ in 0 .. 100 {
		got := unsafe { C.recv(fd, &packet[0], u64(length), 0) }
		if got == length {
			check(packet[0] == if ipv6 { u8(129) } else { u8(0) }, 'receive matching echo reply')!
			return
		}
		check(got < 0 && C.errno == C.EAGAIN, 'wait for echo reply')!
		time.sleep(10 * time.millisecond)
	}
	return error('echo reply timed out')
}

fn qualify() ! {
	boot_id := os.read_file(boot_id_file)!
	check(boot_id.len == 37, 'read a boot identity')!
	status(0, 0, 0)!
	v4 := echo_socket(false)!
	v6 := echo_socket(true)!
	defer {
		C.close(v4)
		C.close(v6)
	}
	probe(v4, false, 16, true)!
	probe(v6, true, 16, true)!
	check_inherited_writer()!
	update('icmp-echo/v2 0 0\n', C.EINVAL)!
	update('icmp-echo/v1 0 length le\n', C.EINVAL)!
	status(0, 0, 0)!
	update('icmp-echo/v1 0 length 8 le\n', 0)!
	status(1, 1, 1)!
	probe(v4, false, 16, false)!
	probe(v6, true, 8, true)!
	update('icmp-echo/v1 0 1\n', C.ESTALE)!
	status(1, 1, 1)!
	update('icmp-echo/v1 1 rollback\n', 0)!
	status(2, 0, 0)!
	probe(v4, false, 16, true)!
	update('icmp-echo/v1 2 rollback\n', C.ENOENT)!
	update('icmp-echo/v1 2 ipv6 not\n', 0)!
	update('icmp-echo/v1 3 0\n', 0)!
	probe(v4, false, 8, false)!
	update('icmp-echo/v1 4 rollback\n', 0)!
	status(5, 1, 0)!
	probe(v4, false, 16, true)!
	probe(v6, true, 8, false)!
	check(os.read_file(boot_id_file)! == boot_id, 'boot identity across apply and rollback')!
}

fn serial(line string) {
	fd := unsafe { C.open(&char(console_path.str), C.O_WRONLY) }
	if fd < 0 {
		println(line)
		return
	}
	text := line + '\n'
	C.write(fd, text.str, u64(text.len))
	C.close(fd)
}

fn main() {
	serial('HWTEST START echo')
	qualify() or {
		serial('LIVEPATCH FAIL ${err.msg()}')
		C.reboot(0x4321fedc)
		exit(1)
	}
	serial('LIVEPATCH PASS apply, replace and rollback on open IPv4 and IPv6 sockets in one boot')
	serial('HWTEST PASS echo')
	C.reboot(0x4321fedc)
}
