// SPDX-License-Identifier: GPL-2.0-or-later
module remoteshare

import desktop.sessionipc
import desktop.windowfb
import desktop.workflowcore
import math { min }

#include <string.h>
#include <unistd.h>

fn C.getuid() u32

$if macos {
	fn C.memset_s(voidptr, uint, int, uint) int
} $else {
	fn C.explicit_bzero(voidptr, uint)
}

const upload_socket_name = 'screen-share-upload'
const upload_request_line = 'POST /file HTTP/1.0\r\n'
const upload_response = 'HTTP/1.0 204 No Content\r\nConnection: close\r\nCache-Control: no-store\r\n\r\n'
const file_upload_request = UploadRequest{
	line: upload_request_line
	limit: file_size_limit
}

struct UploadRequest {
	line string
	limit int
}

pub enum UploadPhase {
	idle
	waiting
	receiving
	acknowledging
	ready
	saved
	failed
}

struct FileUpload {
mut:
	listener     windowfb.Listener
	peer         int = -1
	deadline     i64
	phase        UploadPhase
	header       [2048]u8
	header_len   int
	body         []u8
	received     int
	acknowledged int
}

pub fn (s &Server) upload_phase() UploadPhase { return s.upload.phase }

pub fn (s &Server) upload_poll_fd() int {
	return if s.upload.peer >= 0 { s.upload.peer } else { s.upload.listener.fd }
}

pub fn (s &Server) upload_poll_events() i16 {
	return if s.upload.phase == .acknowledging { C.POLLOUT } else { C.POLLIN }
}

pub fn (mut s Server) arm_upload(now i64) bool {
	if !s.file_available() || s.upload.phase !in [.idle, .saved, .failed]! { return false }
	listener := transfer_listener(upload_socket_name) or {
		unsafe { err.free() }
		s.upload.phase = .failed
		return false
	}
	s.upload = FileUpload{ listener: listener, deadline: now + file_offer_ms, phase: .waiting }
	return true
}

fn transfer_listener(name string) !windowfb.Listener {
	directory := sessionipc.session_runtime_directory()
	defer { unsafe { directory.free() } }
	if !sessionipc.session_private_directory(directory) {
		return error('unsafe screen sharing directory')
	}
	endpoint := directory + '/' + name
	defer { unsafe { endpoint.free() } }
	return windowfb.listen(endpoint)
}

pub fn (mut s Server) cancel_upload() {
	if s.upload.phase != .idle { s.upload.finish(.idle) }
}

pub fn (mut s Server) save_upload(path string, now i64) bool {
	if !s.file_available() || s.upload.phase != .ready { return false }
	if now >= s.upload.deadline {
		s.upload.finish(.failed)
		return false
	}
	if !sessionipc.desktop_peer_connected(s.peer_fd) {
		s.upload.finish(.failed)
		return false
	}
	workflowcore.atomic_save(path, s.upload.body, workflowcore.SaveOptions{
		create_only:     true
		directory_owner: C.getuid()
	}) or {
		unsafe { err.free() }
		return false
	}
	s.upload.finish(.saved)
	return true
}

fn wipe_transfer(data voidptr, length int) {
	$if macos {
		C.memset_s(data, uint(length), 0, uint(length))
	} $else {
		C.explicit_bzero(data, uint(length))
	}
}

fn (mut f FileUpload) finish(phase UploadPhase) {
	f.listener.close()
	if f.peer >= 0 { sessionipc.desktop_close(f.peer) }
	if f.header_len > 0 { wipe_transfer(unsafe { &f.header[0] }, f.header_len) }
	f.clear_body()
	f = FileUpload{ phase: phase }
}

fn (mut f FileUpload) clear_body() {
	if f.body.cap > 0 {
		wipe_transfer(f.body.data, f.body.len)
		unsafe { f.body.free() }
		f.body = []u8{}
	}
}

fn upload_length(value string, limit int) ?int {
	mut first := 0
	mut end := value.len
	for first < end && value[first] in [` `, `\t`]! { first++ }
	for first < end && value[end - 1] in [` `, `\t`]! { end-- }
	if first == end { return none }
	mut length := 0
	for index in first .. end {
		digit := value[index]
		if digit < `0` || digit > `9` { return none }
		length = length * 10 + int(digit - `0`)
		if length > limit { return none }
	}
	return length
}

fn upload_header_equals(name string, lower string) bool {
	if name.len != lower.len { return false }
	for i, byte in name {
		folded := if byte >= `A` && byte <= `Z` { byte + 32 } else { byte }
		if folded != lower[i] { return false }
	}
	return true
}

fn upload_content_length(header string, request UploadRequest) ?int {
	mut length := -1
	mut at := request.line.len
	for at < header.len {
		rest := unsafe { tos(header.str + at, header.len - at) }
		end := rest.index('\r\n') or { return none }
		if end == 0 { break }
		line := unsafe { tos(rest.str, end) }
		colon := line.index(':') or { return none }
		if colon == 0 { return none }
		name := unsafe { tos(line.str, colon) }
		for byte in name {
			if !((byte >= `a` && byte <= `z`) || (byte >= `A` && byte <= `Z`)
				|| (byte >= `0` && byte <= `9`) || byte == `-`) {
				return none
			}
		}
		value := unsafe { tos(line.str + colon + 1, line.len - colon - 1) }
		for byte in value {
			if (byte < 32 && byte != `\t`) || byte > 126 { return none }
		}
		if upload_header_equals(name, 'content-length') {
			if length >= 0 { return none }
			length = upload_length(value, request.limit) or { return none }
		} else if upload_header_equals(name, 'transfer-encoding')
			|| upload_header_equals(name, 'content-encoding') || upload_header_equals(name, 'expect') {
			return none
		}
		at += end + 2
	}
	if length < 0 { return none }
	return length
}

fn (mut f FileUpload) read_header(request UploadRequest) bool {
	n := unsafe { C.recv(f.peer, &f.header[f.header_len], u32(f.header.len - f.header_len), 0) }
	if n < 0 && C.errno in [C.EINTR, C.EAGAIN, C.EWOULDBLOCK]! { return true }
	if n <= 0 { return false }
	f.header_len += n
	for i in 0 .. min(f.header_len, request.line.len) {
		if f.header[i] != request.line[i] { return false }
	}
	header := unsafe { tos(&f.header[0], f.header_len) }
	end := header.index('\r\n\r\n') or { return f.header_len < f.header.len }
	if end < request.line.len - 2 { return false }
	prefix := f.header_len - end - 4
	length := upload_content_length(unsafe { tos(header.str, end + 4) }, request) or { return false }
	if prefix > length { return false }
	f.body = []u8{len: length}
	if prefix > 0 { unsafe { vmemcpy(f.body.data, &f.header[end + 4], prefix) } }
	f.received = prefix
	wipe_transfer(unsafe { &f.header[0] }, f.header_len)
	f.header_len = 0
	f.phase = if prefix == length { .acknowledging } else { .receiving }
	return true
}

fn (mut f FileUpload) read_body() bool {
	remaining := min(file_chunk_size, f.body.len - f.received)
	n := unsafe { C.recv(f.peer, &f.body[f.received], u32(remaining), 0) }
	if n < 0 && C.errno in [C.EINTR, C.EAGAIN, C.EWOULDBLOCK]! { return true }
	if n <= 0 { return false }
	f.received += n
	if f.received == f.body.len { f.phase = .acknowledging }
	return true
}

fn (mut f FileUpload) acknowledge(now i64) bool {
	flags := $if macos { 0 } $else { C.MSG_NOSIGNAL }
	n := unsafe {
		C.send(f.peer, upload_response.str + f.acknowledged,
			u32(upload_response.len - f.acknowledged), flags)
	}
	if n < 0 && C.errno in [C.EINTR, C.EAGAIN, C.EWOULDBLOCK]! { return true }
	if n <= 0 { return false }
	f.acknowledged += n
	if f.acknowledged == upload_response.len {
		sessionipc.desktop_close(f.peer)
		f.peer = -1
		f.phase = .ready
		f.deadline = now + file_offer_ms
	}
	return true
}

fn (mut f FileUpload) receive(request UploadRequest) bool {
	if f.peer < 0 {
		f.peer = accept_owner(f.listener.fd)
		if f.peer < 0 { return true }
		f.listener.close()
	}
	return match f.phase {
		.waiting { f.read_header(request) }
		.receiving { f.read_body() }
		else { false }
	}
}

fn (mut f FileUpload) tick(now i64) {
	if f.deadline == 0 { return }
	if now >= f.deadline {
		f.finish(.failed)
		return
	}
	if f.phase == .ready { return }
	valid := if f.phase == .acknowledging { f.acknowledge(now) } else { f.receive(file_upload_request) }
	if !valid { f.finish(.failed) }
}
