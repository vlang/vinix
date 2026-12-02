// SPDX-License-Identifier: GPL-2.0-or-later
module main

import os
import time

#include <errno.h>
#include <netinet/in.h>
#include <sys/socket.h>
#include <unistd.h>

fn C.socket(int, int, int) int
fn C.connect(int, voidptr, u32) int
fn C.getsockname(int, voidptr, &u32) int
fn C.recv(int, voidptr, u64, int) i64
fn C.send(int, voidptr, u64, int) i64
fn C.close(int) int
fn C.setgid(u32) int
fn C.setuid(u32) int
fn C.htonl(u32) u32
fn C.htons(u16) u16

struct C.in_addr {
	s_addr u32
}

struct C.sockaddr_in {
mut:
	sin_family u16
	sin_port   u16
	sin_addr   C.in_addr
}

fn check(condition bool, message string) {
	if !condition {
		eprintln('PING SMOKE FAIL ${message} (errno ${C.errno})')
		exit(1)
	}
}

fn echo_port(fd int) u16 {
	mut address := C.sockaddr_in{}
	mut length := u32(sizeof(C.sockaddr_in))
	check(C.getsockname(fd, voidptr(&address), &length) == 0, 'read echo identifier')
	return address.sin_port
}

fn wait_for_gateway() {
	fd := C.socket(C.AF_INET, C.SOCK_DGRAM, C.IPPROTO_UDP)
	check(fd >= 0, 'open UDP route probe')
	defer { C.close(fd) }
	gateway := C.sockaddr_in{
		sin_family: C.AF_INET
		sin_port:   C.htons(9)
		sin_addr:   C.in_addr{ s_addr: C.htonl(0x0a000202) }
	}
	for _ in 0 .. 100 {
		if C.connect(fd, voidptr(&gateway), sizeof(C.sockaddr_in)) == 0 {
			return
		}
		time.sleep(100 * time.millisecond)
	}
	check(false, 'QEMU DHCP lease')
}

fn main() {
	check(C.setgid(1000) == 0 && C.setuid(1000) == 0, 'drop privileges')
	for family in [C.AF_INET, C.AF_INET6] {
		protocol := if family == C.AF_INET { C.IPPROTO_ICMP } else { C.IPPROTO_ICMPV6 }
		fd := C.socket(family, C.SOCK_RAW, protocol)
		check(fd < 0 && C.errno == C.EPERM, 'raw socket must require CAP_NET_RAW')
	}
	fd := C.socket(C.AF_INET, C.SOCK_DGRAM, C.IPPROTO_ICMP)
	check(fd >= 0, 'open unprivileged echo socket')
	other := C.socket(C.AF_INET, C.SOCK_DGRAM | C.SOCK_NONBLOCK, C.IPPROTO_ICMP)
	check(other >= 0, 'open second unprivileged echo socket')
	port := echo_port(fd)
	check(port != 0 && echo_port(other) != port, 'assign independent echo identifiers')
	loopback := C.sockaddr_in{
		sin_family: C.AF_INET
		sin_addr:   C.in_addr{ s_addr: C.htonl(0x7f000001) }
	}
	check(C.connect(fd, voidptr(&loopback), sizeof(C.sockaddr_in)) == 0, 'connect echo socket')
	for packet in [[u8(0), 0, 0, 0, 0, 0, 0, 0]!, [u8(8), 1, 0, 0, 0, 0, 0, 0]!] {
		ret := unsafe { C.send(fd, &packet[0], u64(packet.len), 0) }
		check(ret < 0 && C.errno == C.EINVAL, 'reject replies and nonzero request codes')
	}
	request := [u8(8), 0, 0, 0, 0, 0, 0, 7]!
	check(unsafe { C.send(fd, &request[0], u64(request.len), 0) } == request.len, 'send echo request')
	mut reply := [8]u8{}
	check(unsafe { C.recv(fd, &reply[0], u64(reply.len), 0) } == reply.len, 'receive echo reply')
	check(reply[0] == 0 && reply[7] == 7 && unsafe { *&u16(&reply[4]) } == port,
		'kernel rewrites the echo identifier and preserves the sequence')
	ret := unsafe { C.recv(other, &reply[0], u64(reply.len), 0) }
	check(ret < 0 && C.errno == C.EAGAIN, 'another socket cannot read this reply')
	C.close(other)
	C.close(fd)
	wait_for_gateway()
	for destination in ['127.0.0.1', '::1', '10.0.2.2'] {
		result := os.exec(['/bin/ping', '-n', '-c', '2', '-W', '2', destination])
		print(result.output)
		check(result.exit_code == 0 && result.output.contains('2 received'), 'ping ${destination}')
		check(result.output.contains('ttl=') && !result.output.contains('ttl=0 '), 'report hop limit')
	}
	println('PING SMOKE PASS')
}
