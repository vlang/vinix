// SPDX-License-Identifier: GPL-2.0-or-later
module guestfixture

#include <errno.h>
#include <netinet/icmp6.h>
#include <netinet/in.h>
#include <poll.h>
#include <stdio.h>
#include <sys/socket.h>
#include <sys/wait.h>
#include <unistd.h>

struct C.in_addr {
	s_addr u32
}

struct C.in6_addr {
	s6_addr [16]u8
}

struct C.sockaddr_in {
	sin_family u16
	sin_port   u16
	sin_addr   C.in_addr
}

struct C.sockaddr_in6 {
	sin6_family u16
	sin6_port   u16
	sin6_addr   C.in6_addr
}

struct C.iovec {
	iov_base voidptr
	iov_len  uint
}

struct C.msghdr {
mut:
	msg_name       voidptr
	msg_namelen    u32
	msg_iov        &C.iovec
	msg_iovlen     uint
	msg_control    voidptr
	msg_controllen uint
	msg_flags      i32
}

struct C.pollfd {
mut:
	fd      i32
	events  i16
	revents i16
}

fn C.__errno_location() &i32
fn C.socket(i32, i32, i32) i32
fn C.bind(i32, voidptr, u32) i32
fn C.connect(i32, voidptr, u32) i32
fn C.getpeername(i32, voidptr, &u32) i32
fn C.getsockopt(i32, i32, i32, voidptr, &u32) i32
fn C.setsockopt(i32, i32, i32, voidptr, u32) i32
fn C.sendto(i32, voidptr, uint, i32, voidptr, u32) i64
fn C.recvfrom(i32, voidptr, uint, i32, voidptr, &u32) i64
fn C.recvmsg(i32, &C.msghdr, i32) i64
fn C.poll(&C.pollfd, uint, i32) i32
fn C.write(i32, voidptr, uint) i64
fn C.close(i32) i32
fn C.htonl(u32) u32
fn C.htons(u16) u16
fn C.fork() i32
fn C.setgid(u32) i32
fn C.setuid(u32) i32
fn C.waitpid(i32, &i32, i32) i32
fn C._exit(i32)
fn C.pause() i32
fn C.printf(&char, ...) i32
fn C.puts(&char) i32
fn C.fflush(voidptr) i32

fn check(ok bool, step &char) bool {
	if !ok {
		unsafe { C.printf(c'ICMP FAIL: %s (errno %d)\n', step, *C.__errno_location()) }
	}
	return ok
}

fn ready(fd i32) bool {
	mut p := C.pollfd{ fd: fd, events: i16(C.POLLIN) }
	return C.poll(&p, 1, 1000) == 1 && p.revents & i16(C.POLLIN) != 0
}

fn check_ipv4_reply(fd i32) bool {
	mut buf := [64]u8{}
	mut source := C.sockaddr_in{}
	mut length := u32(sizeof(C.sockaddr_in))
	if !check(ready(fd), c'IPv4 readable') { return false }
	for index in 0 .. 2 {
		kind := if index == 0 { u8(8) } else { u8(0) }
		if !check(C.recvfrom(fd, &buf[0], 1, C.MSG_PEEK | C.MSG_TRUNC, unsafe { nil }, unsafe { nil }) == 28,
			c'IPv4 peek and full packet length') {
			return false
		}
		count := C.recvfrom(fd, &buf[0], buf.len, 0, voidptr(&source), &length)
		if !check(count == 28 && buf[0] == 0x45 && buf[9] == 1 && buf[20] == kind && buf[24] == 0x12
			&& source.sin_family == u16(C.AF_INET) && source.sin_addr.s_addr == C.htonl(0x7f000001)
			&& source.sin_port == 0 && length == sizeof(C.sockaddr_in), c'IPv4 echo packet and source') {
			return false
		}
	}
	return true
}

fn ipv4() bool {
	fd := C.socket(C.AF_INET, C.SOCK_RAW | C.SOCK_NONBLOCK, C.IPPROTO_ICMP)
	if !check(fd >= 0, c'IPv4 raw socket') { return false }
	defer { C.close(fd) }
	listener := C.socket(C.AF_INET, C.SOCK_RAW | C.SOCK_NONBLOCK, C.IPPROTO_ICMP)
	if !check(listener >= 0, c'second IPv4 raw socket') { return false }
	defer { C.close(listener) }
	mut loop := C.sockaddr_in{
		sin_family: u16(C.AF_INET)
		sin_port:   C.htons(1234)
		sin_addr:   C.in_addr{ s_addr: C.htonl(0x7f000001) }
	}
	mut value := i32(0)
	mut length := u32(sizeof(i32))
	if !check(C.getsockopt(fd, C.SOL_SOCKET, C.SO_TYPE, &value, &length) == 0 && value == C.SOCK_RAW,
		c'IPv4 SO_TYPE') {
		return false
	}
	loop_size := u32(sizeof(C.sockaddr_in))
	if !check(C.bind(listener, voidptr(&loop), loop_size) == 0 && C.connect(fd, voidptr(&loop), loop_size) == 0,
		c'IPv4 bind and connect') {
		return false
	}
	length = loop_size
	if !check(C.getpeername(fd, voidptr(&loop), &length) == 0 && loop.sin_port == 0, c'IPv4 peer name') {
		return false
	}
	// Echo request with identifier 0x1234, sequence 1 and IPv4 checksum.
	request := [u8(8), 0, 0xe5, 0xca, 0x12, 0x34, 0, 1]!
	return check(C.write(fd, &request[0], request.len) == request.len, c'IPv4 connected write')
		&& check_ipv4_reply(fd) && check_ipv4_reply(listener)
		&& check(C.write(fd, &request[0], request.len) == request.len && ready(fd), c'IPv4 close with packets queued')
}

fn ipv6() bool {
	fd := C.socket(C.AF_INET6, C.SOCK_RAW | C.SOCK_NONBLOCK, C.IPPROTO_ICMPV6)
	if !check(fd >= 0, c'IPv6 raw socket') { return false }
	defer { C.close(fd) }
	mut loop := C.sockaddr_in6{ sin6_family: u16(C.AF_INET6) }
	unsafe { loop.sin6_addr.s6_addr[15] = 1 }
	mut filter := [8]u32{}
	unsafe {
		for i in 0 .. filter.len { filter[i] = ~u32(0) }
		filter[4] &= ~u32(2) // ICMP6_ECHO_REPLY is type 129.
	}
	mut returned := [8]u32{}
	mut length := u32(sizeof(filter))
	if !check(C.setsockopt(fd, C.IPPROTO_ICMPV6, C.ICMP6_FILTER, &filter[0], length) == 0
		&& C.getsockopt(fd, C.IPPROTO_ICMPV6, C.ICMP6_FILTER, &returned[0], &length) == 0
		&& returned[4] == filter[4] && length == sizeof(filter), c'IPv6 ICMP_FILTER') {
		return false
	}
	value := i32(2)
	enabled := i32(1)
	if !check(C.setsockopt(fd, C.SOL_RAW, C.IPV6_CHECKSUM, &value, sizeof(i32)) == 0
		&& C.setsockopt(fd, C.IPPROTO_IPV6, C.IPV6_2292HOPLIMIT, &enabled, sizeof(i32)) == 0
		&& C.setsockopt(fd, C.IPPROTO_IPV6, C.IPV6_RECVHOPLIMIT, &enabled, sizeof(i32)) == 0,
		c'IPv6 checksum and hop-limit options') {
		return false
	}
	// A nonzero incoming checksum verifies replacement before the pseudo-header sum.
	request := [u8(128), 0, 0xff, 0xff, 0x12, 0x34, 0, 1]!
	if !check(C.sendto(fd, &request[0], request.len, 0, unsafe { voidptr(&loop) }, sizeof(C.sockaddr_in6)) == request.len
		&& ready(fd), c'IPv6 echo request and readiness') {
		return false
	}
	mut buf := [64]u8{}
	mut control := [6]u64{}
	mut from := C.sockaddr_in6{}
	vec := C.iovec{ iov_base: unsafe { &buf[0] }, iov_len: buf.len }
	msg := C.msghdr{
		msg_name:       &from
		msg_namelen:    sizeof(C.sockaddr_in6)
		msg_iov:        &vec
		msg_iovlen:     1
		msg_control:    unsafe { &control[0] }
		msg_controllen: sizeof(control)
	}
	if !check(C.recvmsg(fd, &msg, 0) == 8 && buf[0] == 129 && buf[4] == 0x12
		&& from.sin6_family == u16(C.AF_INET6) && from.sin6_port == 0 && msg.msg_controllen == 48
		&& msg.msg_flags == 0, c'IPv6 echo payload and control length') {
		return false
	}
	words := unsafe { &u32(&control[0]) }
	return check(unsafe {
		control[0] == 20 && words[2] == 41 && words[3] == 8 && words[4] > 0
			&& control[3] == 20 && words[8] == 41 && words[9] == 52 && words[10] == words[4]
	},
		c'IPv6 legacy and modern hop-limit messages')
}

fn permissions() bool {
	pid := C.fork()
	if pid == 0 {
		if C.setgid(1000) != 0 || C.setuid(1000) != 0 { C._exit(1) }
		v4 := C.socket(C.AF_INET, C.SOCK_RAW, C.IPPROTO_ICMP)
		e4 := unsafe { *C.__errno_location() }
		v6 := C.socket(C.AF_INET6, C.SOCK_RAW, C.IPPROTO_ICMPV6)
		e6 := unsafe { *C.__errno_location() }
		C._exit(if v4 == -1 && v6 == -1 && e4 == C.EPERM && e6 == C.EPERM { 0 } else { 2 })
	}
	mut status := i32(-1)
	return check(pid > 0 && C.waitpid(pid, &status, 0) == pid && status == 0, c'CAP_NET_RAW required')
}

@[export: 'main']
pub fn fixture_main() i32 {
	if !ipv4() || !ipv6() || !permissions() {
		C.fflush(unsafe { nil })
		return 1
	}
	// Exceed lwIP's raw PCB pool capacity and catch leaked sockets on close.
	for _ in 0 .. 64 {
		if !ipv4() || !ipv6() {
			C.fflush(unsafe { nil })
			return 1
		}
	}
	C.puts(c'ICMP PASS: raw IPv4 and IPv6 echo, options, readiness, privileges and close')
	C.fflush(unsafe { nil })
	for { C.pause() }
	return 0
}
