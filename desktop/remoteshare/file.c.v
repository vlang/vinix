// SPDX-License-Identifier: GPL-2.0-or-later
module remoteshare

import desktop.sessionipc
import desktop.windowfb
import math { min }

#include <sys/stat.h>

fn C.fstat(int, &C.stat) int

const file_offer_ms = 60_000
const file_size_limit = 8 * 1024 * 1024
const file_chunk_size = 32 * 1024
const file_request_line = 'GET /file HTTP/1.0\r\n'
const file_socket_name = 'screen-share-file'

pub enum FilePhase {
	idle
	offered
	sending
	complete
	failed
}

struct FileOffer {
mut:
	listener    windowfb.Listener
	source      int = -1
	peer        int = -1
	deadline    i64
	phase       FilePhase
	remaining   int
	request     [1024]u8
	request_len int
	packet      [file_chunk_size]u8
	length      int
	sent        int
}

pub fn (s &Server) file_phase() FilePhase { return s.file.phase }

pub fn (s &Server) file_available() bool {
	return s.state == .sharing && s.protocol == .ready && s.access == .view_only
}

pub fn (s &Server) file_poll_fd() int {
	return if s.file.peer >= 0 { s.file.peer } else { s.file.listener.fd }
}

pub fn (s &Server) file_poll_events() i16 {
	return if s.file.phase == .sending { C.POLLOUT } else { C.POLLIN }
}

pub fn (mut s Server) offer_file(path string, now i64) bool {
	if !s.file_available() || s.file.source >= 0 || !path.starts_with('/') || path.contains('\x00') {
		return false
	}
	fd := C.open(&char(path.str), C.O_RDONLY | C.O_NOFOLLOW | C.O_NONBLOCK | C.O_CLOEXEC, 0)
	if fd < 0 { return false }
	mut info := C.stat{}
	if C.fstat(fd, unsafe { &info }) != 0 || info.st_mode & C.S_IFMT != C.S_IFREG
		|| info.st_size < 0 || info.st_size > file_size_limit {
		C.close(fd)
		return false
	}
	directory := sessionipc.session_runtime_directory()
	defer { unsafe { directory.free() } }
	if !sessionipc.session_private_directory(directory) {
		C.close(fd)
		return false
	}
	endpoint := directory + '/' + file_socket_name
	defer { unsafe { endpoint.free() } }
	listener := windowfb.listen(endpoint) or {
		C.close(fd)
		unsafe { err.free() }
		return false
	}
	s.file = FileOffer{
		listener:  listener
		source:    fd
		deadline:  now + file_offer_ms
		phase:     .offered
		remaining: int(info.st_size)
	}
	return true
}

pub fn (mut s Server) cancel_file() {
	if s.file.phase != .idle { s.file.finish(.idle) }
}

fn (mut f FileOffer) finish(phase FilePhase) {
	f.listener.close()
	if f.source >= 0 { C.close(f.source) }
	if f.peer >= 0 { sessionipc.desktop_close(f.peer) }
	f = FileOffer{ phase: phase }
}

fn (mut f FileOffer) read_request() bool {
	n := unsafe { C.recv(f.peer, &f.request[f.request_len], u32(f.request.len - f.request_len), 0) }
	if n < 0 && C.errno in [C.EINTR, C.EAGAIN, C.EWOULDBLOCK]! { return true }
	if n <= 0 { return false }
	f.request_len += n
	for i in 0 .. min(f.request_len, file_request_line.len) {
		if f.request[i] != file_request_line[i] { return false }
	}
	request := unsafe { tos(&f.request[0], f.request_len) }
	end := request.index('\r\n\r\n') or { return f.request_len < f.request.len }
	if end < file_request_line.len - 2 || end + 4 != f.request_len { return false }
	// A single fixed resource with no request body or persistent connection.
	header := 'HTTP/1.0 200 OK\r\nConnection: close\r\nContent-Type: application/octet-stream\r\nCache-Control: no-store\r\nContent-Length: ${f.remaining}\r\n\r\n'
	defer { unsafe { header.free() } }
	for i, byte in header { f.packet[i] = byte }
	f.length = header.len
	f.phase = .sending
	return true
}

fn (mut f FileOffer) send_chunk() bool {
	if f.sent == f.length {
		if f.remaining == 0 {
			f.finish(.complete)
			return true
		}
		count := unsafe { C.read(f.source, &f.packet[0], uint(min(f.packet.len, f.remaining))) }
		if count < 0 && C.errno == C.EINTR { return true }
		if count <= 0 { return false }
		f.remaining -= count
		f.length = count
		f.sent = 0
	}
	flags := $if macos { 0 } $else { C.MSG_NOSIGNAL }
	n := unsafe { C.send(f.peer, &f.packet[f.sent], u32(f.length - f.sent), flags) }
	if n < 0 && C.errno in [C.EINTR, C.EAGAIN, C.EWOULDBLOCK]! { return true }
	if n <= 0 { return false }
	f.sent += n
	if f.sent == f.length && f.remaining == 0 { f.finish(.complete) }
	return true
}

fn (mut f FileOffer) tick(now i64) {
	if f.source < 0 { return }
	if now >= f.deadline {
		f.finish(.failed)
		return
	}
	if f.peer < 0 {
		f.peer = accept_owner(f.listener.fd)
		if f.peer < 0 { return }
		f.listener.close()
	}
	if f.phase == .offered && !f.read_request() {
		f.finish(.failed)
		return
	}
	if f.phase == .sending && !f.send_chunk() { f.finish(.failed) }
}
