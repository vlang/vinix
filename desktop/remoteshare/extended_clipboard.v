// SPDX-License-Identifier: GPL-2.0-or-later
module remoteshare

import compress.zlib
import encoding.utf8.validate
import hash.adler32

const clipboard_encoding = u32(0xc0a1e5ce)
const clipboard_utf8 = u32(1)
const clipboard_caps = u32(1) << 24
const clipboard_request = u32(1) << 25
const clipboard_notify = u32(1) << 27
const clipboard_provide = u32(1) << 28
const clipboard_actions = u32(0xff000000)
const clipboard_formats = u32(0x0000ffff)
const clipboard_default_flags = clipboard_utf8 | clipboard_request | clipboard_notify | clipboard_provide
// Allow CRLF to expand a full 4 KiB of LF and leave room for zlib framing.
const extended_wire_limit = 10 * 1024
const extended_decoded_limit = 4 + 2 * max_clipboard + 1

enum ClipboardRequest {
	none
	pending
	sent
}

struct ExtendedClipboard {
mut:
	enabled         bool
	peer_flags      u32 = clipboard_default_flags
	peer_limit      u32 = 20 * 1024 * 1024
	viewer_text     bool
	request         ClipboardRequest
	notify_pending  bool
	waiting_request bool
}

struct DecodedClipboard {
mut:
	data [extended_decoded_limit]u8
	used int
	checksum u32 = 1
}

fn collect_decoded_text(data []u8, context voidptr) int {
	mut decoded := unsafe { &DecodedClipboard(context) }
	if data.len > decoded.data.len - decoded.used { return 0 }
	unsafe { vmemcpy(&decoded.data[decoded.used], data.data, data.len) }
	decoded.used += data.len
	decoded.checksum = adler32.update(decoded.checksum, data)
	return data.len
}

fn (mut decoded DecodedClipboard) clear() {
	wipe_transfer(unsafe { &decoded.data[0] }, decoded.used)
	decoded.used = 0
	decoded.checksum = 1
}

fn (mut decoded DecodedClipboard) inflate(data []u8) bool {
	// The callback aborts on its first oversized chunk. The inflater's
	// internal chunk is 32 KiB, in addition to our smaller destination.
	delivered := zlib.decompress_with_callback(data, collect_decoded_text, unsafe { &decoded }) or {
		unsafe { err.free() }
		return false
	}
	return delivered >= 6 && delivered == decoded.used
}

fn (mut decoded DecodedClipboard) inflate_clipboard(data []u8) bool {
	if decoded.inflate(data) { return true }
	if data.len < 7 || data[data.len - 4..] != [u8(0), 0, 0xff, 0xff] { return false }
	// Some negotiated viewers end at Z_SYNC_FLUSH, an empty stored block
	// on a byte boundary. Append the final empty block and validate the
	// entire resulting stream with its bounded plaintext's checksum.
	mut finished := []u8{len: data.len + 9}
	defer {
		wipe_transfer(finished.data, finished.len)
		unsafe { finished.free() }
	}
	unsafe { vmemcpy(finished.data, data.data, data.len) }
	finished[data.len] = 1
	finished[data.len + 3] = 0xff
	finished[data.len + 4] = 0xff
	decoded.clear()
	_ = decoded.inflate(finished)
	if decoded.used < 6 { return false }
	put_u32(finished.data, finished.len - 4, decoded.checksum)
	decoded.clear()
	return decoded.inflate(finished)
}

// Validate before copying. Count the 4 KiB limit in UTF-8 bytes with LF
// line endings, and add CR before each LF only for the wire representation.
fn normalize_clipboard_text(text string, output &u8, wire bool) int {
	if text.len == 0 || !validate.utf8_string(text) { return 0 }
	mut written := 0
	mut logical := 0
	mut at := 0
	for at < text.len {
		mut byte := text[at]
		if byte == `\r` {
			if at + 1 < text.len && text[at + 1] == `\n` { at++ }
			byte = `\n`
		}
		if (byte < 32 && byte !in [`\t`, `\n`]!) || byte == 127
			|| (byte == 0xc2 && text[at + 1] < 0xa0) || logical == max_clipboard {
			return 0
		}
		if wire && byte == `\n` {
			unsafe { output[written] = `\r` }
			written++
		}
		unsafe { output[written] = byte }
		written++
		logical++
		at++
	}
	return written
}

fn extended_header(data &u8, length int, flags u32) {
	unsafe {
		data[0] = 3 // ServerCutText
		data[1] = 0
		data[2] = 0
		data[3] = 0
	}
	put_u32(data, 4, u32(-length))
	put_u32(data, cut_text_header, flags)
}

fn (mut clip ClipboardTransfer) prepare_extended_output(text string) bool {
	if !clip.extended.enabled || clip.extended.peer_flags & (clipboard_utf8 | clipboard_provide) !=
		clipboard_utf8 | clipboard_provide {
		return false
	}
	mut plain := []u8{len: extended_decoded_limit}
	defer {
		wipe_transfer(plain.data, plain.len)
		unsafe { plain.free() }
	}
	count := normalize_clipboard_text(text, unsafe { &plain[4] }, true)
	notify := u32(count + 1) > clip.extended.peer_limit
	if count == 0 || (notify && clip.extended.peer_flags & clipboard_notify == 0) { return false }
	put_u32(plain.data, 0, u32(count + 1)) // Includes the terminal NUL.
	encoded := zlib.compress(plain[..4 + count + 1]) or {
		unsafe { err.free() }
		return false
	}
	defer {
		wipe_transfer(encoded.data, encoded.len)
		unsafe { encoded.free() }
	}
	length := 4 + encoded.len
	if length > extended_wire_limit { return false }
	extended_header(unsafe { &clip.output[0] }, length, clipboard_utf8 | clipboard_provide)
	unsafe { vmemcpy(&clip.output[cut_text_header + 4], encoded.data, encoded.len) }
	clip.output_len = length
	clip.extended.notify_pending = notify
	clip.extended.waiting_request = notify
	return true
}

fn (mut clip ClipboardTransfer) accept_extended_text(data &u8, length int) {
	clip.reading = false
	if length == 0 {
		clip.clear_input()
		return
	}
	mut compressed := []u8{len: length}
	unsafe { vmemcpy(compressed.data, data, length) }
	defer {
		wipe_transfer(compressed.data, compressed.len)
		unsafe { compressed.free() }
	}
	mut decoded := DecodedClipboard{}
	defer { decoded.clear() }
	if !decoded.inflate_clipboard(compressed) {
		clip.clear_input()
		return
	}
	delivered := decoded.used
	if get_u32(unsafe { &decoded.data[0] }, 0) != u32(delivered - 4)
		|| decoded.data[delivered - 1] != 0 {
		clip.clear_input()
		return
	}
	text := unsafe { tos(&decoded.data[4], delivered - 5) }
	clip.input_len = normalize_clipboard_text(text, unsafe { &clip.input[0] }, false)
	if clip.input_len == 0 {
		// Validation can fail after a partial copy.
		wipe_transfer(unsafe { &clip.input[0] }, max_clipboard)
		clip.clear_input()
		return
	}
	clip.extended.request = .none
	clip.phase = .received
}

fn (mut clip ClipboardTransfer) request_viewer_text() {
	if clip.phase == .waiting && clip.extended.enabled && clip.extended.viewer_text
		&& clip.extended.peer_flags & clipboard_request != 0 && clip.extended.request == .none {
		clip.extended.request = .pending
	}
}

fn (mut clip ClipboardTransfer) read_extended(data &u8, length int) {
	flags := get_u32(data, 0)
	if flags & clipboard_caps != 0 {
		mut fields := 0
		for bit in 0 .. 16 {
			if flags & (u32(1) << bit) != 0 { fields++ }
		}
		if length == 4 + 4 * fields {
			clip.extended.peer_flags = flags
			clip.extended.peer_limit = if flags & clipboard_utf8 != 0 { get_u32(data, 4) } else { u32(0) }
		}
		return
	}
	match flags & clipboard_actions {
		clipboard_notify {
			if length != 4 { return }
			clip.extended.viewer_text = flags & clipboard_utf8 != 0
			if !clip.extended.viewer_text && clip.extended.request == .pending {
				clip.extended.request = .none
			}
			clip.request_viewer_text()
		}
		clipboard_request {
			if length == 4 && flags & clipboard_utf8 != 0 && !clip.extended.notify_pending {
				clip.extended.waiting_request = false
			}
		}
		clipboard_provide {
			if flags & clipboard_formats == clipboard_utf8 && clip.reading {
				clip.accept_extended_text(unsafe { data + 4 }, length - 4)
			}
		}
		else {}
	}
}

fn (clip &ClipboardTransfer) ready_to_write() bool {
	return clip.extended.request == .pending || clip.extended.notify_pending
		|| (clip.output_len > 0 && !clip.extended.waiting_request)
}

fn (mut s Server) queue_clipboard_control(packet ClipboardPacket, flags u32, now i64) {
	length := if packet == .capabilities { 8 } else { 4 }
	extended_header(s.output.data, length, flags)
	// Prefer metadata and request over unsolicited clipboard data.
	if packet == .capabilities { put_u32(s.output.data, cut_text_header + 4, 0) }
	s.clipboard.packet = packet
	s.queue(cut_text_header + length, now)
}

fn (mut s Server) write_clipboard(now i64) bool {
	if s.clipboard.packet == .none {
		if s.clipboard.extended.request == .pending {
			s.clipboard.extended.request = .sent
			s.queue_clipboard_control(.request, clipboard_request | clipboard_utf8, now)
		} else if s.clipboard.extended.notify_pending {
			s.clipboard.extended.notify_pending = false
			s.queue_clipboard_control(.notify, clipboard_notify | clipboard_utf8, now)
		} else if s.clipboard.output_len != 0 && !s.clipboard.extended.waiting_request {
			s.queue_clipboard(now)
		} else {
			return false
		}
	}
	if !s.flush(now) { s.stop() }
	else if s.sent == s.length { s.clear_clipboard_packet() }
	return true
}
