// SPDX-License-Identifier: GPL-2.0-or-later
module main

import desktop.remoteshare
import desktop.sessioncore
import desktop.sessionipc
import desktop.windowfb
import os

fn share_clipboard_test_peer(mut desktop Desktop, now i64) !&windowfb.Connection {
	base := os.join_path(os.temp_dir(), 'vinix-clip-${os.getpid()}')
	previous := os.getenv_opt('VINIX_SESSION_RUNTIME')
	os.mkdir(base)!
	os.setenv('VINIX_SESSION_RUNTIME', base, true)
	defer {
		if value := previous {
			os.setenv('VINIX_SESSION_RUNTIME', value, true)
		} else {
			os.unsetenv('VINIX_SESSION_RUNTIME')
		}
		os.rmdir_all(base) or { panic(err) }
	}
	desktop.screen_share.invite(now)!
	peer := windowfb.connect(sessionipc.session_runtime_directory() + '/screen-share')!
	frame := desktop.screen_share_frame()
	desktop.screen_share.tick(frame, false, now)
	assert desktop.screen_share.approve(frame, now)
	desktop.screen_share.tick(frame, false, now)
	mut data := [64]u8{}
	sessionipc.session_read_exact(peer.fd, &data[0], 12, 100)!
	assert desktop_write_all(peer.fd, &data[0], 12)
	for response_size in [2, 4, 24 + 'Vinix Screen Sharing'.len] {
		desktop.screen_share.tick(frame, false, now)
		desktop.screen_share.tick(frame, false, now)
		sessionipc.session_read_exact(peer.fd, &data[0], response_size, 100)!
		if response_size < 24 {
			one := u8(1)
			assert desktop_write_all(peer.fd, &one, 1)
		}
	}
	assert desktop.screen_share.clipboard_available()
	return peer
}

fn test_screen_share_clipboard_changes_only_on_local_panel_actions() ! {
	pixels := [u32(0), 0, 0, 0]!
	mut desktop := Desktop{
		running: true
		canvas:  Canvas{
			width:           2
			height:          2
			physical_width:  2
			physical_height: 2
			stride:          2
			pixels:          unsafe { &pixels[0] }
		}
	}
	desktop.hub.initialized = true
	desktop.hub.clipboard = &sessioncore.Exchange{}
	now := monotonic_millis()
	mut peer := share_clipboard_test_peer(mut desktop, now)!
	defer {
		desktop.stop_screen_share()
		peer.close()
	}
	assert !desktop.screen_share_clipboard_action(action_screen_share_receive_text, now)
	desktop.tray.flyout = .share
	assert desktop.clipboard.set_local_text('original')
	desktop.record_session_copy('original', C.getpid(), false)
	assert desktop.hub.clipboard.count == 1

	// The remote pointer cannot activate the compositor's clipboard controls.
	desktop.targets << HitTarget{
		action_id: action_screen_share_receive_text
		world:     .desktop
		width:     2
		height:    2
	}
	desktop.screen_share_pointer(remoteshare.InputEvent{ kind: .pointer, buttons: 1 })
	desktop.screen_share_pointer(remoteshare.InputEvent{ kind: .pointer })
	assert desktop.screen_share.clipboard_phase() == .idle

	offer := [u8(6), 0, 0, 0, 0, 0, 0, 1, 0xe9]!
	assert desktop_write_all(peer.fd, &offer[0], u64(offer.len))
	desktop.tick_screen_share(false)
	assert desktop.screen_share.clipboard_phase() == .idle
	assert desktop.hub.clipboard.current.data() == 'original'
	assert desktop.screen_share_clipboard_action(action_screen_share_receive_text, now)
	assert desktop_write_all(peer.fd, &offer[0], u64(offer.len))
	desktop.tick_screen_share(false)
	assert desktop.screen_share.clipboard_phase() == .received
	assert desktop.hub.clipboard.current.data() == 'original'
	assert desktop.hub.clipboard.count == 1

	desktop.close_tray_flyout()
	assert desktop.screen_share.clipboard_phase() == .idle
	desktop.tray.flyout = .share
	assert !desktop.screen_share_clipboard_action(action_screen_share_copy_text, now)

	assert desktop.screen_share_clipboard_action(action_screen_share_receive_text, now)
	assert desktop_write_all(peer.fd, &offer[0], u64(offer.len))
	desktop.tick_screen_share(false)
	assert desktop.screen_share_clipboard_action(action_screen_share_copy_text, now)
	assert desktop.hub.clipboard.current.data() == 'é'
	assert desktop.hub.clipboard.current.sensitive
	assert desktop.clipboard.local_available && desktop.clipboard.local_length == 2
	assert desktop.hub.clipboard.count == 1
	assert desktop.hub.clipboard.history[0].data() == 'original'
	assert !desktop.screen_share_clipboard_action(action_screen_share_send_text, now)

	desktop.record_session_copy('local', C.getpid(), false)
	assert desktop.screen_share_clipboard_action(action_screen_share_send_text, now)
	desktop.tick_screen_share(false)
	mut wire := [13]u8{}
	sessionipc.session_read_exact(peer.fd, &wire[0], 13, 100)!
	assert wire == [u8(3), 0, 0, 0, 0, 0, 0, 5, `l`, `o`, `c`, `a`, `l`]!

	assert desktop.screen_share_clipboard_action(action_screen_share_receive_text, now)
	desktop.hub.policy.clipboard_apps = false
	assert desktop_write_all(peer.fd, &offer[0], u64(offer.len))
	desktop.tick_screen_share(false)
	assert desktop.screen_share.clipboard_phase() == .idle
	assert !desktop.screen_share_clipboard_action(action_screen_share_receive_text, now)
	assert !desktop.screen_share_clipboard_action(action_screen_share_send_text, now)

	desktop.hub.policy.clipboard_apps = true
	assert desktop.screen_share_clipboard_action(action_screen_share_send_text, now)
	desktop.idle.display_off = true
	desktop.tick_screen_share(false)
	assert desktop.screen_share.phase() == .off
	assert desktop.tray.flyout == .none_
	mut byte := u8(0)
	assert desktop_read(peer.fd, &byte, 1) == 0
}
