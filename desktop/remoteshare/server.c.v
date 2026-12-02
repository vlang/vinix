// SPDX-License-Identifier: GPL-2.0-or-later
module remoteshare

import desktop.sessionipc
import desktop.windowfb
import math { max, min }

#include <errno.h>
#include <sys/socket.h>

const invitation_ms = 120_000
const consent_ms = 30_000
const handshake_ms = 10_000
const write_timeout_ms = 10_000
const write_budget = 128 * 1024
const input_capacity = 8

pub enum Phase {
	off
	waiting
	consent
	sharing
}

pub enum Access {
	view_only
	control
}

pub enum InputKind {
	key
	pointer
}

// Pointer coordinates refer to the original framebuffer, before downsampling.
pub struct InputEvent {
pub:
	kind InputKind
	key u32
	down bool
	x int
	y int
	buttons u8
}

enum Protocol {
	version
	security
	init
	ready
}

pub struct Server {
mut:
	listener      windowfb.Listener
	peer_fd       int = -1
	state         Phase
	access        Access
	deadline      i64
	protocol      Protocol
	width         int
	height        int
	source_width  int
	source_height int
	format        PixelFormat
	input         [extended_wire_limit]u8
	used          int
	cut_remaining int
	cut_extended  bool
	clipboard     ClipboardTransfer
	file          FileOffer
	upload        FileUpload
	audio         AudioPlayback
	output        []u8
	length        int
	sent          int
	last_write    i64
	requested     bool
	force_frame   bool
	region        Rect
	changed       bool
	next_frame    i64
	inputs        [input_capacity]InputEvent
	input_head    int
	input_count   int
}

pub fn (s &Server) phase() Phase { return s.state }

pub fn (s &Server) controlling() bool { return s.state == .sharing && s.access == .control }

pub fn (s &Server) input_pending() bool { return s.input_count != 0 }

pub fn (mut s Server) revoke_control() {
	s.revoke_clipboard()
	s.cancel_file()
	s.cancel_upload()
	s.cancel_audio()
	s.access = .view_only
	s.inputs = [input_capacity]InputEvent{}
	s.input_head = 0
	s.input_count = 0
}

pub fn (mut s Server) take_input() ?InputEvent {
	if !s.controlling() || s.input_count == 0 { return none }
	position := s.input_head
	event := s.inputs[position]
	s.inputs[position] = InputEvent{}
	s.input_head = (position + 1) % input_capacity
	s.input_count--
	return event
}

fn (mut s Server) enqueue_input(event InputEvent) {
	position := (s.input_head + s.input_count) % input_capacity
	s.inputs[position] = event
	s.input_count++
}

pub fn (s &Server) input_fd() int {
	return if s.state == .waiting { s.listener.fd } else { s.peer_fd }
}

pub fn (s &Server) input_events() i16 {
	if s.state == .waiting { return C.POLLIN }
	if s.state != .sharing { return 0 }
	return if s.sent < s.length || s.clipboard.ready_to_write() { C.POLLOUT } else { C.POLLIN }
}

pub fn (s &Server) pending_frame() bool { return s.requested && (s.force_frame || s.changed) }

pub fn (mut s Server) invite(now i64) ! {
	if s.state != .off { return error('screen sharing is already open') }
	directory := sessionipc.session_runtime_directory()
	defer { unsafe { directory.free() } }
	if !sessionipc.session_private_directory(directory) {
		return error('unsafe screen sharing directory')
	}
	path := directory + '/screen-share'
	defer { unsafe { path.free() } }
	s.listener = windowfb.listen(path)!
	s.deadline = now + invitation_ms
	s.state = .waiting
}

pub fn (mut s Server) stop() {
	s.listener.close()
	if s.peer_fd >= 0 { sessionipc.desktop_close(s.peer_fd) }
	s.cancel_file()
	s.cancel_upload()
	s.cancel_audio()
	s.reap_canceled_audio()
	s.clear_clipboard_packet()
	if s.output.cap > 0 { unsafe { s.output.free() } }
	// A read can detect a disconnected viewer after the final write in this tick.
	s = Server{
		clipboard: ClipboardTransfer{ send_completed: s.clipboard.send_completed }
		audio: AudioPlayback{ worker: s.audio.worker }
	}
}

fn accept_owner(listener int) int {
	fd := C.accept(listener, unsafe { nil }, unsafe { nil })
	if fd < 0 { return -1 }
	if !sessionipc.desktop_set_cloexec(fd, true) || !sessionipc.desktop_set_nonblocking(fd, true) {
		sessionipc.desktop_close(fd)
		return -1
	}
	// session_peer requires the kernel-reported UID to match our real UID.
	peer := sessionipc.session_peer(fd) or {
		sessionipc.desktop_close(fd)
		return -1
	}
	if peer.pid <= 0 {
		sessionipc.desktop_close(fd)
		return -1
	}
	$if macos {
		option := 1
		if C.setsockopt(fd, C.SOL_SOCKET, C.SO_NOSIGPIPE, unsafe { &option }, u32(sizeof(int))) != 0 {
			sessionipc.desktop_close(fd)
			return -1
		}
	}
	return fd
}

fn (mut s Server) accept(now i64) {
	fd := accept_owner(s.listener.fd)
	if fd < 0 { return }
	s.listener.close()
	s.peer_fd = fd
	s.state = .consent
	s.deadline = now + consent_ms
}

pub fn (mut s Server) approve(frame Frame, now i64) bool {
	return s.approve_with_access(frame, now, .view_only)
}

pub fn (mut s Server) approve_with_access(frame Frame, now i64, access Access) bool {
	if s.state != .consent { return false }
	if now >= s.deadline || !frame.valid() {
		s.stop()
		return false
	}
	s.width, s.height = output_size(frame)
	s.source_width = frame.width
	s.source_height = frame.height
	s.format = default_format()
	s.output = []u8{len: max(cut_text_header + extended_wire_limit, 16 + s.width * s.height * 4)}
	s.access = access
	s.state = .sharing
	s.deadline = now + handshake_ms
	for i, byte in version { s.output[i] = byte }
	s.queue(version.len, now)
	return true
}

fn (mut s Server) queue(length int, now i64) {
	s.length = length
	s.sent = 0
	s.last_write = now
}

fn (mut s Server) flush(now i64) bool {
	if s.sent == s.length { return true }
	flags := $if macos { 0 } $else { C.MSG_NOSIGNAL }
	n := unsafe { C.send(s.peer_fd, &s.output[s.sent], u32(min(write_budget, s.length - s.sent)), flags) }
	if n < 0 && C.errno in [C.EINTR, C.EAGAIN, C.EWOULDBLOCK]! {
		return now - s.last_write < write_timeout_ms
	}
	if n <= 0 { return false }
	s.sent += n
	s.last_write = now
	if s.sent == s.length && s.clipboard.packet == .text {
		s.clipboard.send_completed = true
	}
	return true
}

fn (mut s Server) receive(length int) int {
	if s.used < length {
		n := unsafe { C.recv(s.peer_fd, &s.input[s.used], u32(length - s.used), 0) }
		if n < 0 && C.errno in [C.EINTR, C.EAGAIN, C.EWOULDBLOCK]! { return 0 }
		if n <= 0 { return -1 }
		s.used += n
	}
	return if s.used == length { 1 } else { 0 }
}

fn (mut s Server) initialize(now i64) {
	mut out := unsafe { s.output }
	put_u16(mut out, 0, s.width)
	put_u16(mut out, 2, s.height)
	for pos in 4 .. 24 { out[pos] = 0 }
	out[4] = 32
	out[5] = 24
	out[7] = 1
	out[9] = 255
	out[11] = 255
	out[13] = 255
	out[14] = 16
	out[15] = 8
	out[23] = u8(desktop_name.len)
	for i, byte in desktop_name { out[24 + i] = byte }
	s.queue(24 + desktop_name.len, now)
}

fn (mut s Server) handshake(now i64) bool {
	length := if s.protocol == .version { version.len } else { 1 }
	result := s.receive(length)
	if result <= 0 { return result == 0 }
	match s.protocol {
		.version {
			for i, byte in version {
				if s.input[i] != byte { return false }
			}
			// Unix peer credentials and the compositor's consent gate already
			// control admission. SSH authenticates and encrypts the remote leg.
			s.output[0] = 1
			s.output[1] = 1
			s.queue(2, now)
			s.protocol = .security
		}
		.security {
			if s.input[0] != 1 { return false }
			for pos in 0 .. 4 { s.output[pos] = 0 }
			s.queue(4, now)
			s.protocol = .init
		}
		.init {
			if s.input[0] > 1 { return false }
			s.initialize(now)
			s.protocol = .ready
			s.deadline = 0
		}
		else { return false }
	}
	s.used = 0
	return true
}

fn (mut s Server) read_client(now i64) bool {
	// A bounded number of messages is processed per compositor pass. Giving
	// precedence to a queued frame also preserves pixel-format ordering.
	for _ in 0 .. input_capacity {
		if s.input_count == input_capacity { break }
		if s.cut_remaining > 0 {
			chunk := min(s.cut_remaining, s.input.len)
			result := s.receive(chunk)
			if result <= 0 { return result == 0 }
			if s.cut_extended {
				s.clipboard.read_extended(unsafe { &s.input[0] }, chunk)
				s.clipboard.reading = false
				s.cut_extended = false
			} else if s.clipboard.reading {
				s.clipboard.read_chunk(unsafe { &s.input[0] }, chunk)
			}
			for index in 0 .. chunk { s.input[index] = 0 }
			s.cut_remaining -= chunk
			if s.cut_remaining == 0 && s.clipboard.reading {
				s.clipboard.reading = false
				s.clipboard.phase = .received
			}
			s.used = 0
			if s.clipboard.ready_to_write() { return true }
			continue
		}
		if s.used == 0 {
			result := s.receive(1)
			if result <= 0 { return result == 0 }
		}
		kind := s.input[0]
		mut length := match kind {
			0 { 20 } // SetPixelFormat
			2 { 4 } // SetEncodings header
			3 { 10 } // FramebufferUpdateRequest
			4 { 8 } // KeyEvent
			5 { 6 } // PointerEvent
			6 { 8 } // ClientCutText header
			else { return false }
		}
		// A partial SetEncodings payload already passed the header boundary.
		if s.used < length {
			result := s.receive(length)
			if result <= 0 { return result == 0 }
		}
		data := unsafe { &s.input[0] }
		match kind {
			0 { s.format = choose_format(data) or { return false } }
			2 {
				count := get_u16(data, 2)
				if count > max_encodings { return false }
				length += count * 4
				result := s.receive(length)
				if result <= 0 { return result == 0 }
				mut extended := false
				for i in 0 .. count {
					if get_u32(data, 4 + i * 4) == clipboard_encoding {
						extended = true
						break
					}
				}
				if extended != s.clipboard.extended.enabled {
					s.revoke_clipboard()
					s.clipboard.extended = ExtendedClipboard{ enabled: extended }
				}
				if extended {
					s.queue_clipboard_control(.capabilities, clipboard_caps | clipboard_default_flags, now)
				}
			}
			3 {
				if s.input[1] > 1 { return false }
				rect := requested_rect(data, s.width, s.height)
				s.region = if s.requested { combine_rects(s.region, rect) } else { rect }
				s.requested = true
				s.force_frame = s.force_frame || s.input[1] == 0
			}
			4 {
				if s.controlling() {
					if s.input[1] > 1 { return false }
					s.enqueue_input(InputEvent{ kind: .key, key: get_u32(data, 4), down: s.input[1] == 1 })
				}
				for i in 1 .. length { s.input[i] = 0 }
			}
			5 {
				if s.controlling() {
					x := get_u16(data, 2)
					y := get_u16(data, 4)
					if x >= s.width || y >= s.height { return false }
					s.enqueue_input(InputEvent{
						kind: .pointer
						x: x * (s.source_width - 1) / max(1, s.width - 1)
						y: y * (s.source_height - 1) / max(1, s.height - 1)
						buttons: s.input[1]
					})
				}
			}
			6 {
				wire_length := get_u32(data, 4)
				s.cut_extended = wire_length >> 31 != 0
				text_length := if s.cut_extended { u32(0) - wire_length } else { wire_length }
				if s.cut_extended {
					if !s.clipboard.extended.enabled || text_length < 4 || text_length > extended_wire_limit {
						return false
					}
				} else if text_length > max_clipboard { return false }
				s.cut_remaining = int(text_length)
				s.clipboard.reading = text_length > 0 && s.clipboard.phase == .waiting
			}
			else {}
		}
		s.used = 0
		if s.sent < s.length { return true }
	}
	return true
}

pub fn (mut s Server) tick(frame Frame, presented bool, now i64) {
	s.reap_canceled_audio()
	if s.deadline != 0 && now >= s.deadline {
		s.stop()
		return
	}
	match s.state {
		.off { return }
		.waiting {
			s.accept(now)
			return
		}
		.consent {
			// The viewer waits for the server version. Fail closed if it leaves
			// or sends data before the compositor has authorized a handshake.
			mut byte := u8(0)
			count := unsafe { C.recv(s.peer_fd, &byte, 1, C.MSG_PEEK) }
			if count >= 0 || C.errno !in [C.EINTR, C.EAGAIN, C.EWOULDBLOCK]! { s.stop() }
			return
		}
		.sharing {
			if !frame.valid() || frame.width != s.source_width || frame.height != s.source_height {
				s.stop()
				return
			}
		}
	}
	defer {
		if s.file_available() {
			s.file.tick(now)
			s.upload.tick(now)
			s.audio.tick(s.peer_fd, now)
		}
	}
	if s.clipboard.deadline != 0 && now >= s.clipboard.deadline {
		s.discard_received_clipboard()
		if s.state == .off { return }
	}
	if s.clipboard.output_deadline != 0 && now >= s.clipboard.output_deadline {
		s.cancel_clipboard_send()
		if s.state == .off { return }
	}
	s.changed = s.changed || presented
	if !s.flush(now) {
		s.stop()
		return
	}
	if s.sent < s.length { return }
	s.clear_clipboard_packet()
	if s.protocol != .ready {
		if !s.handshake(now) { s.stop() }
		return
	}
	if s.write_clipboard(now) { return }
	if !s.read_client(now) {
		s.stop()
		return
	}
	if s.write_clipboard(now) { return }
	if !s.pending_frame() || now < s.next_frame { return }
	length := encode_frame(mut s.output, frame, s.width, s.height, s.region, s.format)
	s.queue(length, now)
	s.requested = false
	s.force_frame = false
	s.changed = false
	s.next_frame = now + frame_interval
	if !s.flush(now) { s.stop() }
}
