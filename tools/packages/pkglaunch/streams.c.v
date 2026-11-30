// SPDX-License-Identifier: GPL-2.0-or-later
module pkglaunch

import authproto
import time

#include <sys/socket.h>
#include <unistd.h>
#include <fcntl.h>
#include <poll.h>
#define vinix_launch_poll poll

fn C.vinix_launch_poll(voidptr, u64, int) int
fn C.getgroups(int, &u32) int
fn C.read(int, voidptr, uint) int
fn C.write(int, voidptr, uint) int
fn C.close(int) int
fn C.fcntl(int, int, ...int) int

struct Poll { mut: fd i32 events i16 revents i16 }

pub fn needs_isolation() !bool {
	count := C.getgroups(0, unsafe { nil })
	if count < 0 { return error('cannot inspect application account groups') }
	return count != 0
}

fn ready(fd int, deadline u64) ! {
	mut polling := Poll{ fd: i32(fd), events: 1 }
	for {
		now := time.sys_mono_now()
		if now >= deadline { break }
		timeout := int((deadline - now + 999_999) / 1_000_000)
		result := C.vinix_launch_poll(voidptr(&polling), 1, timeout)
		if result > 0 { return }
		if result == 0 || C.errno != C.EINTR { break }
	}
	return error('isolated package input timed out')
}

fn read_exact(fd int, data voidptr, length int, deadline u64) ! {
	mut at := 0
	for at < length {
		ready(fd, deadline)!
		count := C.read(fd, unsafe { &u8(data) + at }, uint(length - at))
		if count < 0 && C.errno == C.EINTR { continue }
		if count <= 0 { return error('isolated package request was interrupted') }
		at += int(count)
	}
}

fn write_exact(fd int, data voidptr, length int) ! {
	mut at := 0
	for at < length {
		count := C.write(fd, unsafe { &u8(data) + at }, uint(length - at))
		if count < 0 && C.errno == C.EINTR { continue }
		if count <= 0 { return error('isolated package connection was interrupted') }
		at += int(count)
	}
}

pub fn send_request(fd int, request Request) ! {
	text := request.encode()!
	defer { unsafe { text.free() } }
	mut size := [4]u8{}
	for index in 0 .. 4 { size[index] = u8(u32(text.len) >> (index * 8)) }
	write_exact(fd, &size[0], 4)!
	write_exact(fd, text.str, text.len)!
}

pub fn receive_request(fd int) !Request {
	deadline := time.sys_mono_now() + 10_000_000_000
	mut size := [4]u8{}
	read_exact(fd, &size[0], 4, deadline)!
	mut length := u32(0)
	for index in 0 .. 4 { length |= u32(size[index]) << (index * 8) }
	if length == 0 || length > request_limit { return error('invalid isolated package request size') }
	mut bytes := []u8{len: int(length)}
	defer { unsafe { bytes.free() } }
	read_exact(fd, bytes.data, bytes.len, deadline)!
	return decode(unsafe { tos(bytes.data, bytes.len) })
}

// The supervisor only duplicates descriptors the ordinary caller already
// holds. No file is opened as root on behalf of a package or caller.
pub fn send_streams(fd int, streams [3]i32) ! {
	authproto.send_standard_streams(fd, streams)!
}

pub fn receive_streams(fd int) ![3]i32 {
	ready(fd, time.sys_mono_now() + 5_000_000_000)!
	return authproto.receive_standard_streams(fd)
}

pub fn send_result(fd int, request Request, code int) ! {
	text := request.receipt(code)
	defer { unsafe { text.free() } }
	write_exact(fd, text.str, text.len)!
}

pub fn receive_result(fd int, request Request) !int {
	mut bytes := [129]u8{}
	mut used := 0
	for used < bytes.len {
		count := C.read(fd, unsafe { &bytes[used] }, uint(bytes.len - used))
		if count < 0 && C.errno == C.EINTR { continue }
		if count < 0 { return error('isolated application completion was interrupted') }
		if count == 0 {
			if used == 0 { return error('isolated application supervisor closed before reporting completion') }
			// Keep the fixed receive buffer on the stack. A borrowed view passed
			// directly to result() escapes in the manual-free compiler.
			text := unsafe { tos(&bytes[0], used).clone() }
			defer { unsafe { text.free() } }
			return request.result(text)
		}
		used += int(count)
	}
	return error('isolated application completion exceeds its bound')
}
