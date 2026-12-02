// SPDX-License-Identifier: GPL-2.0-or-later
module remoteshare

import desktop.sessionipc

const cut_text_header = 8
const clipboard_consent_ms = 30_000

pub enum ClipboardPhase {
	idle
	waiting
	received
}

enum ClipboardPacket {
	none
	capabilities
	request
	notify
	text
}

struct ClipboardTransfer {
mut:
	input           [2 * max_clipboard]u8
	input_len       int
	phase           ClipboardPhase
	deadline        i64
	reading         bool
	output          [cut_text_header + extended_wire_limit]u8
	output_len      int
	output_deadline i64
	packet          ClipboardPacket
	send_completed  bool
	extended        ExtendedClipboard
}

// RFB 3.8 cut text uses Latin-1. Accept printable text, LF, and tabs.
fn clipboard_character(byte u8) bool {
	return byte in [`\n`, `\t`]! || (byte >= 32 && byte < 127) || byte >= 160
}

fn (mut clip ClipboardTransfer) clear_input() {
	for i in 0 .. clip.input_len { clip.input[i] = 0 }
	clip.input_len = 0
	clip.phase = .idle
	clip.deadline = 0
	clip.reading = false
	clip.extended.request = .none
}

fn (mut clip ClipboardTransfer) read_chunk(bytes &u8, count int) {
	for i in 0 .. count {
		byte := unsafe { bytes[i] }
		if !clipboard_character(byte) {
			clip.clear_input()
			return
		}
		if byte >= 160 {
			clip.input[clip.input_len] = 0xc0 | (byte >> 6)
			clip.input_len++
			clip.input[clip.input_len] = 0x80 | (byte & 0x3f)
		} else {
			clip.input[clip.input_len] = byte
		}
		clip.input_len++
	}
}

fn (mut clip ClipboardTransfer) prepare_output(text string) bool {
	mut at := 0
	for at < text.len {
		mut byte := text[at]
		at++
		if byte == `\r` {
			if at < text.len && text[at] == `\n` { at++ }
			byte = `\n`
		} else if byte >= 128 {
			// A representable non-ASCII character is exactly two UTF-8 bytes.
			if byte !in [u8(0xc2), 0xc3]! || at == text.len || text[at] & 0xc0 != 0x80 {
				clip.clear_output()
				return false
			}
			byte = (byte & 0x1f) << 6 | (text[at] & 0x3f)
			at++
		}
		if !clipboard_character(byte) || clip.output_len == max_clipboard {
			clip.clear_output()
			return false
		}
		clip.output[cut_text_header + clip.output_len] = byte
		clip.output_len++
	}
	clip.output[0] = 3 // ServerCutText
	clip.output[6] = u8(clip.output_len >> 8)
	clip.output[7] = u8(clip.output_len)
	return true
}

fn (mut clip ClipboardTransfer) clear_output() {
	for i in 0 .. cut_text_header + clip.output_len { clip.output[i] = 0 }
	clip.output_len = 0
}

pub fn (s &Server) clipboard_available() bool {
	return s.state == .sharing && s.protocol == .ready && s.access == .view_only
}

pub fn (s &Server) clipboard_phase() ClipboardPhase { return s.clipboard.phase }

pub fn (s &Server) clipboard_send_pending() bool {
	return s.clipboard.output_len != 0 || s.clipboard.packet == .text
}

// Consume the result of a successful full clipboard write to the viewer socket.
pub fn (mut s Server) take_clipboard_send_completed() bool {
	completed := s.clipboard.send_completed
	s.clipboard.send_completed = false
	return completed
}

pub fn (mut s Server) arm_clipboard(now i64) bool {
	if !s.clipboard_available() || s.clipboard.phase != .idle || s.cut_remaining != 0 || s.used != 0 {
		return false
	}
	s.clipboard.phase = .waiting
	s.clipboard.deadline = now + clipboard_consent_ms
	s.clipboard.request_viewer_text()
	return true
}

pub fn (mut s Server) take_clipboard(now i64) ?string {
	if s.clipboard.deadline != 0 && now >= s.clipboard.deadline { s.discard_received_clipboard() }
	if !s.clipboard_available() || s.clipboard.phase != .received { return none }
	if !sessionipc.desktop_peer_connected(s.peer_fd) {
		s.stop()
		return none
	}
	text := unsafe { tos(&s.clipboard.input[0], s.clipboard.input_len).clone() }
	s.clipboard.clear_input()
	return text
}

pub fn (mut s Server) discard_received_clipboard() {
	if s.clipboard.reading {
		// Keep the framing count to drain the rest of the message.
		for i in 0 .. s.used { s.input[i] = 0 }
	}
	s.clipboard.clear_input()
	s.cancel_clipboard_packet(.request)
}

pub fn (mut s Server) send_clipboard(text string, now i64) bool {
	if !s.clipboard_available() || s.clipboard_send_pending()
		|| text.len == 0 || text.len > 2 * max_clipboard {
		return false
	}
	if !s.clipboard.prepare_extended_output(text) && !s.clipboard.prepare_output(text) { return false }
	s.clipboard.output_deadline = now + clipboard_consent_ms
	return true
}

fn (mut s Server) clear_clipboard_packet() {
	if s.clipboard.packet == .none { return }
	for i in 0 .. s.length { s.output[i] = 0 }
	s.length = 0
	s.sent = 0
	if s.clipboard.packet == .text { s.clipboard.output_deadline = 0 }
	s.clipboard.packet = .none
}

pub fn (mut s Server) revoke_clipboard() {
	s.discard_received_clipboard()
	s.cancel_clipboard_send()
}

pub fn (mut s Server) cancel_clipboard_send() {
	if s.clipboard.output_len != 0 { s.clipboard.clear_output() }
	s.clipboard.output_deadline = 0
	s.clipboard.extended.notify_pending = false
	s.clipboard.extended.waiting_request = false
	if s.clipboard.packet in [.notify, .text]! { s.cancel_clipboard_packet(s.clipboard.packet) }
}

fn (mut s Server) cancel_clipboard_packet(packet ClipboardPacket) {
	if s.clipboard.packet != packet { return }
	// A partial wire message cannot be retracted or followed by pixels.
	if s.sent > 0 && s.sent < s.length {
		s.stop()
		return
	}
	s.clear_clipboard_packet()
}

fn (mut s Server) queue_clipboard(now i64) {
	length := cut_text_header + s.clipboard.output_len
	for i in 0 .. length { s.output[i] = s.clipboard.output[i] }
	s.clipboard.clear_output()
	s.clipboard.packet = .text
	s.queue(length, now)
}
