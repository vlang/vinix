// SPDX-License-Identifier: GPL-2.0-or-later
module remoteshare

import compress.zlib
import desktop.sessionipc
import desktop.windowfb
import os
import time
import tools.packages.audiopcm

fn screen_share_test_root() string {
	return os.getenv_opt('VINIX_SCREEN_SHARE_TEST_ROOT') or { os.temp_dir() }
}

fn connect_test_peer(mut server Server, now i64) !&windowfb.Connection {
	base := os.join_path(screen_share_test_root(), 'vinix-share-${os.getpid()}')
	old_base := os.getenv_opt('VINIX_SESSION_RUNTIME')
	os.mkdir(base)!
	defer {
		if previous := old_base {
			os.setenv('VINIX_SESSION_RUNTIME', previous, true)
		} else {
			os.unsetenv('VINIX_SESSION_RUNTIME')
		}
	}
	os.setenv('VINIX_SESSION_RUNTIME', base, true)
	server.invite(now)!
	path := sessionipc.session_runtime_directory() + '/screen-share'
	assert os.lstat(path)!.mode & 0o777 == 0o600
	peer := windowfb.connect(path)!
	server.tick(Frame{}, false, now)
	assert server.phase() == .consent
	assert !os.exists(path)
	// This test retires the listening endpoint immediately, including the lock.
	os.rmdir_all(base)!
	return peer
}

fn send_bytes(fd int, data []u8) {
	assert C.write(fd, data.data, u32(data.len)) == data.len
}

fn read_bytes(fd int, length int) ![]u8 {
	out := []u8{len: length}
	sessionipc.session_read_exact(fd, out.data, length, 100)!
	return out
}

fn no_bytes_available(fd int) bool {
	mut byte := u8(0)
	return C.recv(fd, &byte, 1, C.MSG_PEEK) < 0 && C.errno in [C.EAGAIN, C.EWOULDBLOCK]!
}

fn finish_handshake(mut server Server, peer_fd int, frame Frame, now i64, access Access) ! {
	if access == .view_only { assert server.approve(frame, now) }
	else { assert server.approve_with_access(frame, now, access) }
	server.tick(frame, true, now)
	assert read_bytes(peer_fd, version.len)! == version.bytes()
	send_bytes(peer_fd, 'RFB 0'.bytes())
	server.tick(frame, false, now)
	assert no_bytes_available(peer_fd)
	send_bytes(peer_fd, '03.008\n'.bytes())
	server.tick(frame, false, now)
	server.tick(frame, false, now)
	assert read_bytes(peer_fd, 2)! == [u8(1), 1]
	send_bytes(peer_fd, [u8(1)])
	server.tick(frame, false, now)
	server.tick(frame, false, now)
	assert read_bytes(peer_fd, 4)! == [u8(0), 0, 0, 0]
	send_bytes(peer_fd, [u8(1)])
	server.tick(frame, false, now)
	server.tick(frame, false, now)
	init := read_bytes(peer_fd, 24 + desktop_name.len)!
	width, height := output_size(frame)
	assert get_u16(init.data, 0) == width
	assert get_u16(init.data, 2) == height
	assert init[4..8] == [u8(32), 24, 0, 1]
	assert get_u32(init.data, 20) == u32(desktop_name.len)
	assert init[24..].bytestr() == desktop_name
}

fn test_consent_and_view_only_rfb() ! {
	mut server := Server{}
	defer { server.stop() }
	mut peer := connect_test_peer(mut server, 100)!
	defer { peer.close() }
	pixels := [u32(0xffffff), 0x123456, 0xff0000, 0, 0xffffffff, 0x00ff00, 0x0000ff, 0, 0xffffff,
		0xffffffff]!
	frame := Frame{ pixels: unsafe { &pixels[0] }, width: 4, height: 2, stride: 5 }
	server.tick(frame, true, 200)
	assert no_bytes_available(peer.fd)
	finish_handshake(mut server, peer.fd, frame, 300, .view_only)!

	// A key, pointer click and split clipboard message have no side effects.
	send_bytes(peer.fd, [u8(4), 1, 0, 0, 0, 0, 0, 97, 5, 1, 0, 1, 0, 0, 6, 0, 0, 0, 0, 0, 0, 3,
		97])
	server.tick(frame, false, 310)
	assert no_bytes_available(peer.fd)
	assert !server.input_pending()
	assert !server.approve_with_access(frame, 311, .control)
	send_bytes(peer.fd, [u8(98), 99, 3, 0, 0, 1, 0, 0, 0, 2, 0, 1])
	server.tick(frame, false, 320)
	update := read_bytes(peer.fd, 24)!
	assert update == [u8(0), 0, 0, 1, 0, 1, 0, 0, 0, 2, 0, 1, 0, 0, 0, 0, 0x56, 0x34, 0x12, 0,
		0, 0, 0xff, 0]

	// The viewer can request a big-endian RGB565 update and block for redraws.
	send_bytes(peer.fd, [u8(0), 0, 0, 0, 16, 16, 1, 1, 0, 31, 0, 63, 0, 31, 11, 5, 0, 0, 0, 0,
		3, 1, 0, 0, 0, 1, 0, 2, 0, 1])
	server.tick(frame, false, 530)
	assert no_bytes_available(peer.fd)
	server.tick(frame, true, 540)
	assert read_bytes(peer.fd, 20)! == [u8(0), 0, 0, 1, 0, 0, 0, 1, 0, 2, 0, 1, 0, 0, 0, 0, 0x07,
		0xe0, 0x00, 0x1f]
	send_bytes(peer.fd, [u8(3), 0, 0, 4, 0, 0, 0, 2, 0, 1])
	server.tick(frame, false, 750)
	assert read_bytes(peer.fd, 4)! == [u8(0), 0, 0, 0]
	server.stop()
	assert server.phase() == .off
	assert server.input_fd() == -1
	mut byte := u8(0)
	assert C.recv(peer.fd, &byte, 1, 0) == 0
}

fn test_deny_and_eager_peer_never_receive_pixels() ! {
	mut server := Server{}
	defer { server.stop() }
	mut first := connect_test_peer(mut server, 100)!
	defer { first.close() }
	server.stop()
	mut byte := u8(0)
	assert C.recv(first.fd, &byte, 1, 0) == 0
	mut second := connect_test_peer(mut server, 200)!
	defer { second.close() }
	send_bytes(second.fd, [u8(1)])
	server.tick(Frame{}, false, 210)
	assert server.phase() == .off
	assert C.recv(second.fd, &byte, 1, 0) <= 0
}

fn test_expired_consent_disconnects_without_a_handshake() ! {
	mut server := Server{}
	defer { server.stop() }
	mut peer := connect_test_peer(mut server, 100)!
	defer { peer.close() }
	server.tick(Frame{}, false, 100 + consent_ms)
	assert server.phase() == .off
	mut byte := u8(0)
	assert C.recv(peer.fd, &byte, 1, 0) == 0
}

fn test_bounded_backpressure_discards_pending_frame_on_disconnect() ! {
	mut server := Server{}
	defer { server.stop() }
	mut peer := connect_test_peer(mut server, 100)!
	defer { peer.close() }
	pixels := []u32{len: max_width * max_height}
	frame := Frame{ pixels: pixels.data, width: max_width, height: max_height, stride: max_width }
	finish_handshake(mut server, peer.fd, frame, 200, .view_only)!
	buffer_size := 4096
	assert C.setsockopt(server.input_fd(), C.SOL_SOCKET, C.SO_SNDBUF, &buffer_size, u32(sizeof(int))) == 0
	send_bytes(peer.fd, [u8(3), 0, 0, 0, 0, 0, 2, 128, 1, 224])
	server.tick(frame, false, 300)
	assert server.state == .sharing && server.sent < server.length
	server.tick(frame, false, 300 + write_timeout_ms)
	assert server.state == .off && server.output.cap == 0
}

fn test_geometry_change_ends_the_grant() ! {
	mut server := Server{}
	defer { server.stop() }
	mut peer := connect_test_peer(mut server, 100)!
	defer { peer.close() }
	pixels := [u32(0), 0]!
	frame := Frame{ pixels: unsafe { &pixels[0] }, width: 2, height: 1, stride: 2 }
	finish_handshake(mut server, peer.fd, frame, 200, .view_only)!
	server.tick(Frame{ ...frame, width: 1 }, true, 300)
	assert server.phase() == .off
	mut byte := u8(0)
	assert C.recv(peer.fd, &byte, 1, 0) == 0
}

fn test_control_delivers_ordered_input_and_can_be_revoked() ! {
	mut server := Server{}
	defer { server.stop() }
	mut peer := connect_test_peer(mut server, 100)!
	defer { peer.close() }
	pixels := []u32{len: 1280 * 960}
	frame := Frame{ pixels: pixels.data, width: 1280, height: 960, stride: 1280 }
	finish_handshake(mut server, peer.fd, frame, 200, .control)!
	assert server.controlling()
	assert !server.clipboard_available()
	assert !server.arm_clipboard(200)
	assert !server.send_clipboard('local text', 200)
	send_bytes(peer.fd, [u8(4), 1, 0])
	server.tick(frame, false, 210)
	assert !server.input_pending()
	send_bytes(peer.fd, [u8(0), 0, 0, 0, 97, 5, 1, 2, 127, 1, 223, 4, 0, 0, 0, 0, 0, 0, 97])
	server.tick(frame, false, 220)
	assert server.take_input()? == InputEvent{ kind: .key, key: 97, down: true }
	assert server.take_input()? == InputEvent{ kind: .pointer, x: 1279, y: 959, buttons: 1 }
	assert server.take_input()? == InputEvent{ kind: .key, key: 97 }
	assert !server.input_pending()

	for key in 0 .. input_capacity + 2 {
		send_bytes(peer.fd, [u8(4), 1, 0, 0, 0, 0, 0, u8(key)])
	}
	server.tick(frame, false, 230)
	assert server.input_count == input_capacity
	assert server.take_input()?.key == 0
	server.tick(frame, false, 240)
	assert server.input_count == input_capacity
	assert server.take_input()?.key == 1
	server.revoke_control()
	assert server.phase() == .sharing && !server.controlling() && !server.input_pending()
	server.tick(frame, false, 250)
	assert !server.input_pending()
	assert !server.approve_with_access(frame, 260, .control)
}

fn test_clipboard_requires_one_local_send_or_receive_per_transfer() ! {
	mut server := Server{}
	defer { server.stop() }
	mut peer := connect_test_peer(mut server, 100)!
	defer { peer.close() }
	pixels := [u32(0)]!
	frame := Frame{ pixels: unsafe { &pixels[0] }, width: 1, height: 1, stride: 1 }
	assert !server.arm_clipboard(100)
	assert !server.send_clipboard('local text', 100)
	finish_handshake(mut server, peer.fd, frame, 200, .view_only)!

	// Arming cannot reclassify a message that has already started.
	send_bytes(peer.fd, [u8(6), 0, 0, 0, 0, 0, 0, 2, `a`])
	server.tick(frame, false, 250)
	assert !server.arm_clipboard(250)
	send_bytes(peer.fd, [u8(`b`)])
	server.tick(frame, false, 251)
	assert server.clipboard_phase() == .idle
	assert no_bytes_available(peer.fd)

	assert server.arm_clipboard(260)
	send_bytes(peer.fd, [u8(6), 0, 0, 0, 0, 0, 0, 3, `M`])
	server.tick(frame, false, 270)
	assert server.clipboard_phase() == .waiting
	assert server.take_clipboard(270) == none
	send_bytes(peer.fd, [u8(0xfc), `\n`, 6, 0, 0, 0, 0, 0, 0, 1, `x`])
	server.tick(frame, false, 280)
	assert server.clipboard_phase() == .received
	assert !server.arm_clipboard(280)
	text := server.take_clipboard(280)?
	assert text == 'Mü\n'
	unsafe { text.free() }
	assert server.take_clipboard(281) == none
	assert no_bytes_available(peer.fd)

	assert !server.send_clipboard('unsupported €', 290)
	assert !server.send_clipboard('unsafe \x1b', 290)
	assert !server.send_clipboard('', 290)
	assert server.send_clipboard('Café\r\n\t', 290)
	assert !server.send_clipboard('second send', 290)
	assert no_bytes_available(peer.fd)
	assert !server.take_clipboard_send_completed()
	server.tick(frame, false, 290)
	assert read_bytes(peer.fd, 14)! == [u8(3), 0, 0, 0, 0, 0, 0, 6, `C`, `a`, `f`, 0xe9, `\n`, `\t`]
	server.tick(frame, false, 291)
	assert no_bytes_available(peer.fd)
	assert server.output[..14] == []u8{len: 14}
	assert server.take_clipboard_send_completed()
	assert !server.take_clipboard_send_completed()
}

fn test_clipboard_enforces_bounds_and_expires_or_revokes_transfers() ! {
	mut server := Server{}
	defer { server.stop() }
	mut peer := connect_test_peer(mut server, 100)!
	defer { peer.close() }
	pixels := [u32(0)]!
	frame := Frame{ pixels: unsafe { &pixels[0] }, width: 1, height: 1, stride: 1 }
	finish_handshake(mut server, peer.fd, frame, 200, .view_only)!

	assert server.arm_clipboard(300)
	send_bytes(peer.fd, [u8(6), 0, 0, 0, 0, 0, 0, 3, `a`, 0, `b`])
	server.tick(frame, false, 301)
	assert server.clipboard_phase() == .idle
	assert server.clipboard.input[0] == 0
	assert server.take_clipboard(301) == none

	assert server.arm_clipboard(310)
	mut wire := []u8{len: cut_text_header + max_clipboard, init: 0xe9}
	wire[0] = 6
	for index in 1 .. cut_text_header { wire[index] = 0 }
	wire[6] = u8(max_clipboard >> 8)
	send_bytes(peer.fd, wire)
	for _ in 0 .. 4 { server.tick(frame, false, 320) }
	assert server.clipboard_phase() == .received
	text := server.take_clipboard(320)?
	assert text == 'é'.repeat(max_clipboard)
	assert server.send_clipboard(text, 320)
	server.tick(frame, false, 320)
	wire[0] = 3
	assert read_bytes(peer.fd, wire.len)! == wire
	assert server.take_clipboard_send_completed()
	unsafe { text.free() }
	assert !server.send_clipboard('a'.repeat(max_clipboard + 1), 320)
	assert no_bytes_available(peer.fd)

	assert server.arm_clipboard(400)
	send_bytes(peer.fd, [u8(6), 0, 0, 0, 0, 0, 0, 1, `a`])
	server.tick(frame, false, 401)
	assert server.clipboard_phase() == .received
	assert server.take_clipboard(400 + clipboard_consent_ms) == none
	assert server.clipboard_phase() == .idle

	assert server.arm_clipboard(40_000)
	send_bytes(peer.fd, [u8(6), 0, 0, 0, 0, 0, 0, 2, `a`])
	server.tick(frame, false, 40_001)
	assert server.input[0] == `a`
	server.tick(frame, false, 40_000 + clipboard_consent_ms)
	assert server.clipboard_phase() == .idle
	assert server.input[0] == 0
	assert !server.arm_clipboard(70_000)
	send_bytes(peer.fd, [u8(`b`)])
	server.tick(frame, false, 70_001)
	assert server.take_clipboard(70_001) == none

	assert server.arm_clipboard(80_000)
	send_bytes(peer.fd, [u8(6), 0, 0, 0, 0, 0, 0, 1, `b`])
	server.tick(frame, false, 80_001)
	assert server.send_clipboard('expiry', 80_001)
	server.tick(frame, false, 80_001 + clipboard_consent_ms)
	assert server.clipboard_phase() == .idle
	assert no_bytes_available(peer.fd)
	assert !server.take_clipboard_send_completed()

	assert server.arm_clipboard(120_000)
	send_bytes(peer.fd, [u8(6), 0, 0, 0, 0, 0, 0, 1, `c`])
	server.tick(frame, false, 120_001)
	assert server.send_clipboard('revocation', 120_001)
	server.revoke_control()
	assert server.clipboard_phase() == .idle
	server.tick(frame, false, 120_002)
	assert no_bytes_available(peer.fd)
	assert server.phase() == .sharing
	assert !server.take_clipboard_send_completed()

	assert server.send_clipboard('stop', 120_003)
	server.stop()
	assert server.clipboard_phase() == .idle
	assert !server.take_clipboard_send_completed()
	mut byte := u8(0)
	assert C.recv(peer.fd, &byte, 1, 0) == 0
}

fn test_cancel_clipboard_send_closes_a_partially_written_transport_message() ! {
	mut server := Server{}
	defer { server.stop() }
	mut peer := connect_test_peer(mut server, 100)!
	defer { peer.close() }
	pixels := [u32(0)]!
	frame := Frame{ pixels: unsafe { &pixels[0] }, width: 1, height: 1, stride: 1 }
	finish_handshake(mut server, peer.fd, frame, 200, .view_only)!

	assert server.send_clipboard('pending', 300)
	server.queue_clipboard(300)
	assert server.clipboard_send_pending()
	send_bytes(server.input_fd(), server.output[..cut_text_header])
	server.sent = cut_text_header
	server.cancel_clipboard_send()
	assert server.phase() == .off
	assert !server.clipboard_send_pending()
	assert !server.take_clipboard_send_completed()
	assert read_bytes(peer.fd, cut_text_header)! == [u8(3), 0, 0, 0, 0, 0, 0, 7]
	mut byte := u8(0)
	assert C.recv(peer.fd, &byte, 1, 0) == 0
}

fn test_clipboard_write_completes_once_after_a_partial_write() ! {
	mut server := Server{}
	defer { server.stop() }
	mut peer := connect_test_peer(mut server, 100)!
	defer { peer.close() }
	pixels := [u32(0)]!
	frame := Frame{ pixels: unsafe { &pixels[0] }, width: 1, height: 1, stride: 1 }
	finish_handshake(mut server, peer.fd, frame, 200, .view_only)!
	assert server.send_clipboard('pending', 300)
	server.queue_clipboard(300)
	send_bytes(server.peer_fd, server.output[..cut_text_header])
	server.sent = cut_text_header
	// Artificially exhaust the socket's capacity after the first write.
	padding := [4096]u8{}
	mut buffered := 0
	for count := C.write(server.peer_fd, &padding[0], u32(padding.len)); count > 0;
		count = C.write(server.peer_fd, &padding[0], u32(padding.len)) {
		buffered += count
	}
	for C.write(server.peer_fd, &padding[0], 1) > 0 { buffered++ }
	assert C.errno in [C.EAGAIN, C.EWOULDBLOCK]!
	server.tick(frame, false, 301)
	assert server.sent == cut_text_header && !server.take_clipboard_send_completed()
	assert read_bytes(peer.fd, cut_text_header + buffered)![..cut_text_header] == [u8(3), 0, 0, 0, 0, 0, 0, 7]
	// A bad message closes the share in the same tick as the final write.
	send_bytes(peer.fd, [u8(0xff)])
	server.tick(frame, false, 302)
	assert server.phase() == .off
	assert read_bytes(peer.fd, 7)!.bytestr() == 'pending'
	assert server.take_clipboard_send_completed()
	assert !server.take_clipboard_send_completed()
}

fn test_closed_viewer_does_not_complete_clipboard_send() ! {
	mut server := Server{}
	defer { server.stop() }
	mut peer := connect_test_peer(mut server, 100)!
	defer { peer.close() }
	pixels := [u32(0)]!
	frame := Frame{ pixels: unsafe { &pixels[0] }, width: 1, height: 1, stride: 1 }
	finish_handshake(mut server, peer.fd, frame, 200, .view_only)!
	assert server.send_clipboard('pending', 300)
	peer.close()
	server.tick(frame, false, 300)
	assert server.phase() == .off
	assert !server.take_clipboard_send_completed()
}

fn viewer_extended(flags u32, body []u8) []u8 {
	mut wire := []u8{len: cut_text_header + 4 + body.len}
	wire[0] = 6
	put_u32(wire.data, 4, u32(-(4 + body.len)))
	put_u32(wire.data, cut_text_header, flags)
	if body.len > 0 { unsafe { vmemcpy(&wire[cut_text_header + 4], body.data, body.len) } }
	return wire
}

fn viewer_utf8_payload(text string, sync_flush bool) ![]u8 {
	mut plain := []u8{len: 5 + text.len}
	put_u32(plain.data, 0, u32(text.len + 1))
	unsafe { vmemcpy(&plain[4], text.str, text.len) }
	if !sync_flush { return zlib.compress(plain) }
	// A zlib header, a nonfinal stored block, then the empty sync block.
	mut encoded := [u8(0x78), 0x01, 0, u8(plain.len), u8(plain.len >> 8),
		u8(~u16(plain.len)), u8(~u16(plain.len) >> 8)]
	encoded << plain
	encoded << [u8(0), 0, 0, 0xff, 0xff]
	return encoded
}

fn read_extended_packet(fd int, flags u32) ![]u8 {
	header := read_bytes(fd, cut_text_header)!
	assert header[0] == 3
	length := -int(i32(get_u32(header.data, 4)))
	assert length >= 4 && length <= extended_wire_limit
	message := read_bytes(fd, length)!
	assert get_u32(message.data, 0) == flags
	return message[4..].clone()
}

fn negotiate_extended(mut server Server, fd int, frame Frame, now i64) ! {
	send_bytes(fd, [u8(2), 0, 0, 2, 0, 0, 0, 0, 0xc0, 0xa1, 0xe5, 0xce])
	server.tick(frame, false, now)
	assert read_extended_packet(fd, clipboard_caps | clipboard_default_flags)! == [u8(0), 0, 0, 0]
}

fn test_extended_clipboard_unicode_round_trip_is_single_use() ! {
	mut server := Server{}
	defer { server.stop() }
	mut peer := connect_test_peer(mut server, 100)!
	defer { peer.close() }
	pixels := [u32(0)]!
	frame := Frame{ pixels: unsafe { &pixels[0] }, width: 1, height: 1, stride: 1 }
	finish_handshake(mut server, peer.fd, frame, 200, .view_only)!
	negotiate_extended(mut server, peer.fd, frame, 240)!
	notify := viewer_extended(clipboard_notify | clipboard_utf8, [])
	request := viewer_extended(clipboard_request | clipboard_utf8, [])
	text := '日本語 🇻🇮\nПривет\tمرحبا'
	wire_text := '日本語 🇻🇮\r\nПривет\tمرحبا'
	wire := viewer_extended(clipboard_provide | clipboard_utf8, viewer_utf8_payload(wire_text, true)!)
	send_bytes(peer.fd, notify)
	send_bytes(peer.fd, request)
	send_bytes(peer.fd, wire)
	server.tick(frame, false, 250)
	assert server.clipboard_phase() == .idle
	assert no_bytes_available(peer.fd)
	assert server.arm_clipboard(260)
	server.tick(frame, false, 260)
	assert read_extended_packet(peer.fd, clipboard_request | clipboard_utf8)!.len == 0
	assert !server.take_clipboard_send_completed()
	send_bytes(peer.fd, wire[..cut_text_header + 5])
	server.tick(frame, false, 261)
	assert server.take_clipboard(261) == none
	send_bytes(peer.fd, wire[cut_text_header + 5..])
	send_bytes(peer.fd, wire)
	server.tick(frame, false, 262)
	assert server.take_clipboard(262)? == text
	assert server.take_clipboard(263) == none
	assert no_bytes_available(peer.fd)

	// Extension without client Caps uses the protocol's default size.
	assert server.send_clipboard(text, 270)
	server.tick(frame, false, 270)
	plaintext := zlib.decompress(read_extended_packet(peer.fd, clipboard_provide | clipboard_utf8)!)!
	assert get_u32(plaintext.data, 0) == u32(wire_text.len + 1)
	assert plaintext[4..plaintext.len - 1].bytestr() == wire_text
	assert plaintext.last() == 0
	assert server.take_clipboard_send_completed()
	assert !server.take_clipboard_send_completed()

	// A viewer that advertises zero asks for an announcement first.
	send_bytes(peer.fd, viewer_extended(clipboard_caps | clipboard_default_flags, [u8(0), 0, 0, 0]))
	server.tick(frame, false, 280)
	assert server.send_clipboard(text, 281)
	server.tick(frame, false, 281)
	assert read_extended_packet(peer.fd, clipboard_notify | clipboard_utf8)!.len == 0
	assert !server.take_clipboard_send_completed()
	server.tick(frame, false, 282)
	assert no_bytes_available(peer.fd)
	send_bytes(peer.fd, request)
	send_bytes(peer.fd, request)
	server.tick(frame, false, 283)
	assert zlib.decompress(read_extended_packet(peer.fd, clipboard_provide | clipboard_utf8)!)! == plaintext
	assert server.take_clipboard_send_completed()
	server.tick(frame, false, 284)
	assert !server.take_clipboard_send_completed()
	assert no_bytes_available(peer.fd)
}

fn test_extended_clipboard_rejects_invalid_text_and_revokes_pending_packets() ! {
	mut server := Server{}
	defer { server.stop() }
	mut peer := connect_test_peer(mut server, 100)!
	defer { peer.close() }
	pixels := [u32(0)]!
	frame := Frame{ pixels: unsafe { &pixels[0] }, width: 1, height: 1, stride: 1 }
	finish_handshake(mut server, peer.fd, frame, 200, .view_only)!
	negotiate_extended(mut server, peer.fd, frame, 240)!

	for invalid in ['bad\x00text', 'bad\x1btext', 'bad\xc2\x85text', 'bad\xc0\xa0text',
		'€'.repeat(max_clipboard / 3 + 1), '界'.repeat(25_000)] {
		assert !server.send_clipboard(invalid, 250)
		assert server.arm_clipboard(250)
		wire := viewer_extended(clipboard_provide | clipboard_utf8, viewer_utf8_payload(invalid, false)!)
		send_bytes(peer.fd, wire)
		server.tick(frame, false, 251)
		assert server.clipboard_phase() == .idle
		assert server.clipboard.input[0] == 0
		assert server.take_clipboard(252) == none
	}
	line_breaks := '\n'.repeat(max_clipboard)
	assert server.send_clipboard(line_breaks, 260)
	server.tick(frame, false, 260)
	plaintext := zlib.decompress(read_extended_packet(peer.fd, clipboard_provide | clipboard_utf8)!)!
	assert plaintext[4..plaintext.len - 1].bytestr() == '\r\n'.repeat(max_clipboard)

	assert server.arm_clipboard(270)
	wire := viewer_extended(clipboard_provide | clipboard_utf8, viewer_utf8_payload('秘密', false)!)
	send_bytes(peer.fd, wire[..cut_text_header + 5])
	server.tick(frame, false, 270)
	server.tick(frame, false, 270 + clipboard_consent_ms)
	assert !server.arm_clipboard(270 + clipboard_consent_ms)
	send_bytes(peer.fd, wire[cut_text_header + 5..])
	server.tick(frame, false, 271 + clipboard_consent_ms)
	assert server.take_clipboard(271 + clipboard_consent_ms) == none

	send_bytes(peer.fd, viewer_extended(clipboard_caps | clipboard_default_flags, [u8(0), 0, 0, 0]))
	server.tick(frame, false, 40_000)
	assert server.send_clipboard('秘密', 40_001)
	server.tick(frame, false, 40_001)
	assert read_extended_packet(peer.fd, clipboard_notify | clipboard_utf8)!.len == 0
	server.revoke_control()
	send_bytes(peer.fd, viewer_extended(clipboard_request | clipboard_utf8, []))
	server.tick(frame, false, 40_002)
	assert no_bytes_available(peer.fd)

	// Signed INT32_MIN must be rejected without attempting to buffer it.
	send_bytes(peer.fd, [u8(6), 0, 0, 0, 0x80, 0, 0, 0])
	server.tick(frame, false, 40_003)
	assert server.phase() == .off
}

fn test_local_file_offer_is_bounded_and_one_shot() ! {
	mut server := Server{}
	defer { server.stop() }
	mut rfb := connect_test_peer(mut server, 100)!
	defer { rfb.close() }
	pixels := [u32(0), 0, 0, 0]!
	frame := Frame{ pixels: unsafe { &pixels[0] }, width: 2, height: 2, stride: 2 }
	base := os.join_path(screen_share_test_root(), 'vinix-file-${os.getpid()}')
	old_base := os.getenv_opt('VINIX_SESSION_RUNTIME')
	os.mkdir(base)!
	os.setenv('VINIX_SESSION_RUNTIME', base, true)
	defer {
		if previous := old_base { os.setenv('VINIX_SESSION_RUNTIME', previous, true) }
		else { os.unsetenv('VINIX_SESSION_RUNTIME') }
		os.rmdir_all(base) or { panic(err) }
	}
	source := base + '/selected-test-file'
	payload := '0123456789abcdef'.repeat(file_chunk_size / 8) + '\x00end'
	os.write_file(source, payload)!
	assert !server.offer_file(source, 101)
	finish_handshake(mut server, rfb.fd, frame, 200, .view_only)!
	assert !server.offer_file(base, 201)
	os.symlink(source, base + '/alias')!
	assert !server.offer_file(base + '/alias', 201)
	os.write_file(base + '/oversized', '')!
	os.truncate(base + '/oversized', u64(file_size_limit + 1))!
	assert !server.offer_file(base + '/oversized', 201)

	assert server.offer_file(source, 210)
	assert !server.offer_file(source, 211)
	endpoint := sessionipc.session_runtime_directory() + '/' + file_socket_name
	assert os.lstat(endpoint)!.mode & 0o777 == 0o600
	mut bad := windowfb.connect(endpoint)!
	send_bytes(bad.fd, 'GET /etc/passwd HTTP/1.0\r\n\r\n'.bytes())
	server.tick(frame, false, 212)
	assert server.file_phase() == .failed
	mut byte := u8(0)
	assert C.recv(bad.fd, &byte, 1, 0) == 0
	bad.close()
	assert server.phase() == .sharing

	assert server.offer_file(source, 220)
	os.mv(source, base + '/previous')!
	os.write_file(source, 'replacement')!
	output := base + '/received'
	curl := os.find_abs_path_of_executable('curl')!
	mut receiver := os.new_process(curl)
	defer { receiver.close() }
	receiver.set_args(['-q', '--fail', '--silent', '--show-error', '--http1.0', '--max-time', '5',
		'--noproxy', '*', '--unix-socket', endpoint, '--output', output, 'http://localhost/file'])
	receiver.run()
	for tick in 0 .. 3500 {
		server.tick(frame, false, 220 + tick)
		if !receiver.is_alive() { break }
		time.sleep(time.millisecond)
	}
	receiver.wait()
	assert receiver.code == 0
	assert os.read_file(output)! == payload
	assert server.file_phase() == .complete
	assert server.file_poll_fd() < 0
	assert !os.exists(endpoint)

	assert server.offer_file(source, 4000)
	server.tick(frame, false, 4000 + file_offer_ms)
	assert server.file_phase() == .failed
	assert !os.exists(endpoint)
	assert server.offer_file(base + '/previous', 65_000)
	mut sending := windowfb.connect(endpoint)!
	defer { sending.close() }
	send_bytes(sending.fd, 'GET /file HTTP/1.0\r\n\r\n'.bytes())
	server.tick(frame, false, 65_001)
	assert server.file_phase() == .sending
	header := 'HTTP/1.0 200 OK\r\nConnection: close\r\nContent-Type: application/octet-stream\r\nCache-Control: no-store\r\nContent-Length: ${payload.len}\r\n\r\n'
	assert read_bytes(sending.fd, header.len)!.bytestr() == header
	server.cancel_file()
	assert server.file_phase() == .idle
	assert !os.exists(endpoint)
	assert C.recv(sending.fd, &byte, 1, 0) == 0

	assert server.offer_file(source, 66_000)
	mut pending := windowfb.connect(endpoint)!
	defer { pending.close() }
	send_bytes(pending.fd, 'GET /file HTTP/1.0\r\n'.bytes())
	server.tick(frame, false, 66_001)
	assert no_bytes_available(pending.fd)
	send_bytes(pending.fd, '\r\n'.bytes())
	rfb.close()
	server.tick(frame, false, 66_002)
	assert server.phase() == .off
	count := C.recv(pending.fd, &byte, 1, 0)
	assert count == 0 || (count < 0 && C.errno == C.ECONNRESET)
}

fn test_incoming_file_curl_requires_explicit_no_replace_save() ! {
	mut server := Server{}
	defer { server.stop() }
	mut rfb := connect_test_peer(mut server, 100)!
	defer { rfb.close() }
	pixels := [u32(0), 0, 0, 0]!
	frame := Frame{ pixels: unsafe { &pixels[0] }, width: 2, height: 2, stride: 2 }
	finish_handshake(mut server, rfb.fd, frame, 200, .view_only)!
	base := os.join_path(os.real_path(screen_share_test_root()), 'vinix-upload-${os.getpid()}')
	previous := os.getenv_opt('VINIX_SESSION_RUNTIME')
	os.mkdir(base, mode: 0o700)!
	os.setenv('VINIX_SESSION_RUNTIME', base, true)
	defer {
		server.stop()
		if value := previous { os.setenv('VINIX_SESSION_RUNTIME', value, true) }
		else { os.unsetenv('VINIX_SESSION_RUNTIME') }
		os.rmdir_all(base) or { panic(err) }
	}
	endpoint := sessionipc.session_runtime_directory() + '/' + upload_socket_name
	assert !os.exists(endpoint)
	assert server.arm_upload(210)
	assert !server.arm_upload(211)
	assert os.lstat(endpoint)!.mode & 0o777 == 0o600
	payload := '0123456789abcdef'.repeat(file_chunk_size / 8) + '\x00end'
	source := base + '/from-viewer'
	os.write_file(source, payload)!
	mut sender := os.new_process(os.find_abs_path_of_executable('curl')!)
	defer { sender.close() }
	sender.set_args(['-q', '--fail', '--silent', '--show-error', '--http1.0', '--max-time', '5',
		'--noproxy', '*', '--unix-socket', endpoint, '--header', 'Content-Type: application/octet-stream',
		'--header', 'Expect:', '--data-binary', '@' + source, 'http://localhost/file'])
	output := base + '/saved-by-owner'
	assert !server.save_upload(output, 211)
	sender.run()
	for tick in 0 .. 3500 {
		server.tick(frame, false, 212 + tick)
		if !sender.is_alive() { break }
		time.sleep(time.millisecond)
	}
	sender.wait()
	assert sender.code == 0
	assert server.upload_phase() == .ready
	assert server.upload_poll_fd() < 0
	assert !os.exists(endpoint)
	assert !os.exists(output)
	assert !server.save_upload(source, 3800)
	assert os.read_file(source)! == payload
	os.symlink(source, base + '/link')!
	assert !server.save_upload(base + '/link', 3801)
	os.mkdir(base + '/public')!
	os.chmod(base + '/public', 0o777)!
	assert !server.save_upload(base + '/public/target', 3802)
	assert !os.exists(base + '/public/target')
	assert !server.save_upload(base + '/public/../escape', 3803)
	assert server.save_upload(output, 3804)
	assert os.read_file(output)! == payload
	assert os.lstat(output)!.mode & 0o777 == 0o600
	assert server.upload_phase() == .saved
	assert server.upload.body.cap == 0
	assert !server.save_upload(base + '/second', 3805)
	assert !os.exists(base + '/second')

	assert server.arm_upload(3806)
	mut pending := windowfb.connect(endpoint)!
	send_bytes(pending.fd, (upload_request_line + 'Content-Length: 1\r\n\r\nx').bytes())
	server.tick(frame, false, 3807)
	server.tick(frame, false, 3808)
	assert read_bytes(pending.fd, upload_response.len)!.bytestr() == upload_response
	pending.close()
	assert server.upload_phase() == .ready
	send_bytes(rfb.fd, [u8(3), 0, 0, 0, 0, 0, 0, 2, 0, 2])
	rfb.close()
	assert !server.save_upload(base + '/disconnected', 3809)
	assert !os.exists(base + '/disconnected')
	assert server.upload_phase() == .failed
	assert server.upload.body.cap == 0
}

fn test_incoming_file_rejects_ambiguous_requests_and_revokes_pending_bytes() ! {
	mut server := Server{}
	defer { server.stop() }
	mut rfb := connect_test_peer(mut server, 100)!
	defer { rfb.close() }
	pixels := [u32(0)]!
	frame := Frame{ pixels: unsafe { &pixels[0] }, width: 1, height: 1, stride: 1 }
	base := os.join_path(os.real_path(screen_share_test_root()), 'vinix-upload-gate-${os.getpid()}')
	previous := os.getenv_opt('VINIX_SESSION_RUNTIME')
	os.mkdir(base, mode: 0o700)!
	os.setenv('VINIX_SESSION_RUNTIME', base, true)
	defer {
		server.stop()
		if value := previous { os.setenv('VINIX_SESSION_RUNTIME', value, true) }
		else { os.unsetenv('VINIX_SESSION_RUNTIME') }
		os.rmdir_all(base) or { panic(err) }
	}
	assert !server.arm_upload(100)
	finish_handshake(mut server, rfb.fd, frame, 200, .view_only)!
	endpoint := sessionipc.session_runtime_directory() + '/' + upload_socket_name
	for headers in ['Content-Length: 9999999999\r\n', 'Content-Length: -1\r\n',
		'Content-Length: 0\r\nContent-length: 0\r\n', 'Transfer-Encoding: chunked\r\n',
		'Content-Length: 0\r\nContent-Encoding: gzip\r\n', 'Content-Length: 0\r\nExpect: 100-continue\r\n',
		'Content-Length: 0\r\n\r\na', 'Accept: ' + 'x'.repeat(2048)] {
		assert server.arm_upload(210)
		mut peer := windowfb.connect(endpoint)!
		send_bytes(peer.fd, (upload_request_line + headers + '\r\n').bytes())
		server.tick(frame, false, 211)
		assert server.upload_phase() == .failed
		assert server.upload.body.cap == 0
		assert !os.exists(endpoint)
		peer.close()
		assert server.phase() == .sharing
	}
	assert server.arm_upload(220)
	mut partial := windowfb.connect(endpoint)!
	send_bytes(partial.fd, 'POST /fi'.bytes())
	server.tick(frame, false, 221)
	assert server.upload_phase() == .waiting
	send_bytes(partial.fd, 'le HTTP/1.0\r\nContent-Length: 5\r\n\r\nab'.bytes())
	server.tick(frame, false, 222)
	assert server.upload_phase() == .receiving
	assert server.upload.received == 2
	server.tick(frame, false, 220 + file_offer_ms)
	assert server.upload_phase() == .failed
	assert server.upload.body.cap == 0
	partial.close()
	assert server.arm_upload(62_000)
	mut complete := windowfb.connect(endpoint)!
	send_bytes(complete.fd, (upload_request_line + 'Content-Length: 0\r\n\r\n').bytes())
	server.tick(frame, false, 62_001)
	server.tick(frame, false, 62_002)
	assert read_bytes(complete.fd, upload_response.len)!.bytestr() == upload_response
	complete.close()
	assert server.upload_phase() == .ready
	server.revoke_control()
	assert server.upload_phase() == .idle
	assert !server.save_upload(base + '/revoked', 62_003)
	assert server.arm_upload(62_004)
	mut abandoned := windowfb.connect(endpoint)!
	send_bytes(abandoned.fd, (upload_request_line + 'Content-Length: 4\r\n\r\nhad').bytes())
	server.tick(frame, false, 62_005)
	assert server.upload.received == 3
	rfb.close()
	server.tick(frame, false, 62_006)
	assert server.phase() == .off
	assert server.upload_phase() == .idle
	assert server.upload.body.cap == 0
	mut byte := u8(0)
	assert C.recv(abandoned.fd, &byte, 1, 0) == 0
	abandoned.close()
}

fn test_audio_clip_consent_bounds_and_revoke() ! {
	mut server := Server{}
	mut rfb := connect_test_peer(mut server, 100)!
	pixels := [u32(0)]!
	frame := Frame{ pixels: unsafe { &pixels[0] }, width: 1, height: 1, stride: 1 }
	base := os.join_path(os.real_path(screen_share_test_root()), 'vinix-audio-gate-${os.getpid()}')
	previous := os.getenv_opt('VINIX_SESSION_RUNTIME')
	os.mkdir(base, mode: 0o700)!
	os.setenv('VINIX_SESSION_RUNTIME', base, true)
	defer {
		server.stop()
		rfb.close()
		if value := previous { os.setenv('VINIX_SESSION_RUNTIME', value, true) }
		else { os.unsetenv('VINIX_SESSION_RUNTIME') }
		os.rmdir_all(base) or { panic(err) }
	}
	assert !server.arm_audio(110)
	finish_handshake(mut server, rfb.fd, frame, 200, .control)!
	endpoint := sessionipc.session_runtime_directory() + '/' + audio_socket_name
	assert !server.arm_audio(201)
	assert !os.exists(endpoint)
	server.revoke_control()
	for request in ['POST /file HTTP/1.0\r\nContent-Length: 4\r\n\r\n1234',
		'POST /audio HTTP/1.0\r\nContent-Length: 0\r\n\r\n',
		'POST /audio HTTP/1.0\r\nContent-Length: 3\r\n\r\n123',
		'POST /audio HTTP/1.0\r\nContent-Length: 4\r\n\r\n12345',
		'POST /audio HTTP/1.0\r\nContent-Length: ${audiopcm.clip_limit + 4}\r\n\r\n',
		'POST /audio HTTP/1.0\r\nContent-Length: 4\r\nContent-Encoding: gzip\r\n\r\n1234']! {
		assert server.arm_audio(210)
		assert !server.arm_audio(211)
		assert os.lstat(endpoint)!.mode & 0o777 == 0o600
		mut peer := windowfb.connect(endpoint)!
		send_bytes(peer.fd, request.bytes())
		server.tick(frame, false, 212)
		assert server.audio_phase() == .failed
		assert server.audio.worker == 0
		assert server.audio.transfer.body.cap == 0
		assert !os.exists(endpoint)
		peer.close()
	}
	assert server.arm_audio(220)
	mut pending := windowfb.connect(endpoint)!
	send_bytes(pending.fd, 'POST /au'.bytes())
	server.tick(frame, false, 221)
	assert !os.exists(endpoint)
	send_bytes(pending.fd, 'dio HTTP/1.0\r\nContent-Length: 8\r\n\r\n1234'.bytes())
	server.tick(frame, false, 222)
	assert server.audio.transfer.received == 4
	assert server.audio.worker == 0
	server.revoke_control()
	assert server.audio_phase() == .idle
	assert server.audio.transfer.body.cap == 0
	assert server.audio_poll_fd() == -1
	pending.close()
	assert server.arm_audio(230)
	server.tick(frame, false, 230 + audio_receive_ms)
	assert server.audio_phase() == .failed
	assert !os.exists(endpoint)
	assert server.arm_audio(31_000)
	mut abandoned := windowfb.connect(endpoint)!
	send_bytes(abandoned.fd, 'POST /audio HTTP/1.0\r\nContent-Length: 4\r\n\r\n'.bytes())
	server.tick(frame, false, 31_001)
	abandoned.close()
	server.tick(frame, false, 31_002)
	assert server.audio_phase() == .failed
	assert server.audio.transfer.body.cap == 0
	assert server.arm_audio(31_003)
	rfb.close()
	server.tick(frame, false, 31_004)
	assert server.phase() == .off
	assert server.audio_phase() == .idle
	assert !os.exists(endpoint)
}

fn test_audio_playback_completion_does_not_wait_for_the_upload_reply() ! {
	mut server := Server{}
	mut rfb := connect_test_peer(mut server, 100)!
	defer {
		server.stop()
		rfb.close()
	}
	pixels := [u32(0)]!
	frame := Frame{ pixels: unsafe { &pixels[0] }, width: 1, height: 1, stride: 1 }
	finish_handshake(mut server, rfb.fd, frame, 200, .view_only)!
	for status in [1, 0] {
		mut pair := [2]i32{}
		assert C.socketpair(C.AF_UNIX, C.SOCK_STREAM, 0, &pair[0]) == 0
		assert sessionipc.desktop_set_nonblocking(pair[0], true)
		// Leave the uploader connected while exhausting its response queue.
		padding := [4096]u8{}
		for C.write(pair[0], &padding[0], u32(padding.len)) > 0 {}
		for C.write(pair[0], &padding[0], 1) > 0 {}
		assert C.errno in [C.EAGAIN, C.EWOULDBLOCK]!
		worker := C.fork()
		assert worker >= 0
		if worker == 0 { C._exit(status) }
		server.audio = AudioPlayback{
			phase: .playing
			worker: worker
			transfer: FileUpload{ peer: pair[0], phase: .acknowledging, deadline: 1000 }
		}
		deadline := sessionipc.monotonic_millis() + 1000
		for server.audio.worker > 0 && sessionipc.monotonic_millis() < deadline {
			server.tick(frame, false, 210)
			time.sleep(time.millisecond)
		}
		assert server.audio.worker == 0
		if status == 0 {
			assert server.audio.phase == .playing && server.audio.transfer.acknowledged == 0
			assert server.take_audio_playback_completed()
		} else {
			assert server.audio.phase == .failed
		}
		assert !server.take_audio_playback_completed()
		sessionipc.desktop_close(pair[1])
		server.tick(frame, false, 211)
		assert server.audio.phase == .failed && !server.take_audio_playback_completed()
	}
}
