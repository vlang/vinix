// SPDX-License-Identifier: GPL-2.0-or-later
module airdrop

import os
import time

#include <arpa/inet.h>
#include <errno.h>
#include <fcntl.h>
#include <poll.h>
#include <sys/socket.h>
#include <unistd.h>

struct C.sockaddr_in {
mut:
	sin_family u16
	sin_port   u16
	sin_addr   C.in_addr
	sin_len    u8 // Darwin only
}

struct C.in_addr {
	s_addr u32
}

struct C.pollfd {
	fd      int
	events  i16
	revents i16
}

fn C.inet_pton(int, &char, voidptr) int
fn C.inet_ntop(int, voidptr, &char, u32) &char
fn C.htons(u16) u16
fn C.socket(int, int, int) int
fn C.bind(int, voidptr, u32) int
fn C.listen(int, int) int
fn C.accept(int, voidptr, voidptr) int
fn C.connect(int, voidptr, u32) int
fn C.setsockopt(int, int, int, voidptr, u32) int
fn C.getsockopt(int, int, int, voidptr, &u32) int
fn C.recvfrom(int, voidptr, uint, int, voidptr, &u32) int
fn C.sendto(int, voidptr, uint, int, voidptr, u32) int
fn C.send(int, voidptr, uint, int) int
fn C.recv(int, voidptr, uint, int) int
fn C.poll(voidptr, uint, int) int

fn local_address(port u16) C.sockaddr_in {
	mut addr := C.sockaddr_in{
		sin_family: C.AF_INET
		sin_port:   C.htons(port)
	}
	$if macos {
		unsafe { addr.sin_len = u8(sizeof(C.sockaddr_in)) }
	}
	return addr
}

fn address(ip string, port u16) !C.sockaddr_in {
	mut addr := local_address(port)
	if unsafe { C.inet_pton(C.AF_INET, &char(ip.str), &addr.sin_addr) } != 1 {
		return error('Enter an IPv4 address, such as 192.168.1.25.')
	}
	return addr
}

fn ip_string(addr &C.sockaddr_in) string {
	mut buffer := [16]char{}
	unsafe {
		if C.inet_ntop(C.AF_INET, &addr.sin_addr, &buffer[0], sizeof(buffer)) != nil {
			return cstring_to_vstring(&buffer[0])
		}
	}
	return ''
}

fn socket(kind int) !int {
	fd := C.socket(C.AF_INET, kind, 0)
	if fd < 0 || C.fcntl(fd, C.F_SETFL, C.O_NONBLOCK) < 0
		|| C.fcntl(fd, C.F_SETFD, C.FD_CLOEXEC) < 0 {
		if fd >= 0 {
			C.close(fd)
		}
		return error('Could not open a network socket.')
	}
	return fd
}

fn socket_option(fd int, option int) bool {
	value := i32(1)
	return C.setsockopt(fd, C.SOL_SOCKET, option, unsafe { &value }, sizeof(i32)) == 0
}

fn bind_socket(fd int, port u16) ! {
	addr := local_address(port)
	if C.bind(fd, unsafe { voidptr(&addr) }, sizeof(C.sockaddr_in)) != 0 {
		return error('Could not listen on port ${port}.')
	}
}

fn poll_socket(fd int, how i16, ms int) !bool {
	mut item := C.pollfd{ fd: fd, events: how }
	rc := unsafe { C.poll(&item, 1, ms) }
	if rc < 0 && C.errno != C.EINTR {
		return error('The network socket failed.')
	}
	return rc > 0
}

fn wait_socket(fd int, how i16, deadline i64, decisions chan bool) ! {
	for {
		if decisions.closed {
			return error('Transfer cancelled.')
		}
		left := deadline - time.ticks()
		if left <= 0 {
			return error('The other device did not respond in time.')
		}
		if poll_socket(fd, how, int(if left < 100 { left } else { 100 }))! {
			return
		}
	}
}

fn connect(ip string, port u16, decisions chan bool) !int {
	addr := address(ip, port)!
	fd := socket(C.SOCK_STREAM)!
	mut connected := false
	defer {
		if !connected {
			C.close(fd)
		}
	}
	rc := C.connect(fd, unsafe { voidptr(&addr) }, sizeof(C.sockaddr_in))
	if rc < 0 {
		if C.errno != C.EINPROGRESS {
			return error('Could not connect to ${ip}:${port} (${os.posix_get_error_msg(C.errno)}).')
		}
		wait_socket(fd, C.POLLOUT, time.ticks() + 5000, decisions)!
		mut reason := i32(0)
		mut length := u32(sizeof(i32))
		if unsafe { C.getsockopt(fd, C.SOL_SOCKET, C.SO_ERROR, &reason, &length) } != 0 || reason != 0 {
			return error('Could not connect. Check that the other device is ready to receive.')
		}
	}
	connected = true
	return fd
}

struct Wire {
	fd        int
	decisions chan bool
mut:
	timeout_ms i64 = 8000
}

fn (w Wire) read(mut data []u8) ! {
	deadline := time.ticks() + w.timeout_ms
	mut offset := 0
	for offset < data.len {
		wait_socket(w.fd, C.POLLIN, deadline, w.decisions)!
		n := unsafe { C.recv(w.fd, &u8(data.data) + offset, uint(data.len - offset), 0) }
		if n == 0 {
			return error('The other device closed the transfer.')
		}
		if n < 0 {
			if C.errno in [C.EINTR, C.EAGAIN, C.EWOULDBLOCK] {
				continue
			}
			return error('The connection was interrupted.')
		}
		offset += int(n)
	}
}

fn (w Wire) write(data []u8) ! {
	deadline := time.ticks() + w.timeout_ms
	mut offset := 0
	for offset < data.len {
		wait_socket(w.fd, C.POLLOUT, deadline, w.decisions)!
		n := unsafe { C.send(w.fd, &u8(data.data) + offset, uint(data.len - offset), send_flags()) }
		if n <= 0 {
			if n < 0 && C.errno in [C.EINTR, C.EAGAIN, C.EWOULDBLOCK] {
				continue
			}
			return error('The connection was interrupted.')
		}
		offset += int(n)
	}
}

fn protect_pipe(fd int) ! {
	$if macos {
		if !socket_option(fd, C.SO_NOSIGPIPE) {
			return error('Could not configure the connection.')
		}
	}
}

fn send_flags() int {
	$if macos {
		return 0
	} $else {
		return C.MSG_NOSIGNAL
	}
}
