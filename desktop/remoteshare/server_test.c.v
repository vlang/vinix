// SPDX-License-Identifier: GPL-2.0-or-later
module remoteshare

import desktop.sessionipc
import desktop.windowfb
import os

fn connect_test_peer(mut server Server, now i64) !&windowfb.Connection {
	base := os.join_path(os.temp_dir(), 'vinix-share-${os.getpid()}')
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
