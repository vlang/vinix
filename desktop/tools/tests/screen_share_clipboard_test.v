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

fn test_file_offer_requires_local_selection_and_stops_with_the_share() ! {
	pixels := [u32(0), 0, 0, 0]!
	base := os.join_path(os.temp_dir(), 'vinix-offer-${os.getpid()}')
	os.mkdir(base)!
	outgoing := base + '/outgoing.bin'
	os.write_file(outgoing, 'selected file')!
	mut desktop := Desktop{
		running: true
		next_id: 1
		home: base
		canvas: Canvas{ width: 2, height: 2, physical_width: 2, physical_height: 2, stride: 2,
			pixels: unsafe { &pixels[0] } }
	}
	mut peer := share_clipboard_test_peer(mut desktop, monotonic_millis())!
	previous := os.getenv_opt('VINIX_SESSION_RUNTIME')
	os.setenv('VINIX_SESSION_RUNTIME', base, true)
	defer {
		desktop.stop_screen_share()
		peer.close()
		if value := previous { os.setenv('VINIX_SESSION_RUNTIME', value, true) }
		else { os.unsetenv('VINIX_SESSION_RUNTIME') }
		os.rmdir_all(base) or { panic(err) }
	}
	desktop.open_screen_share_file_dialog()
	assert !desktop.hub.dialog.share_file
	desktop.tray.flyout = .share
	desktop.targets << HitTarget{
		action_id: action_screen_share_offer_file
		world: .desktop
		width: 2
		height: 2
	}
	desktop.screen_share_pointer(remoteshare.InputEvent{ kind: .pointer, buttons: 1 })
	desktop.screen_share_pointer(remoteshare.InputEvent{ kind: .pointer })
	assert !desktop.hub.dialog.share_file
	endpoint := sessionipc.session_runtime_directory() + '/screen-share-file'
	desktop.open_screen_share_file_dialog()
	assert desktop.hub.dialog.share_file
	assert desktop.windows.len == 1
	assert !os.exists(endpoint)
	for row in 0 .. desktop.hub.dialog.count {
		if desktop.hub.dialog.entries[row].str() == 'outgoing.bin' {
			assert desktop.handle_shell_dialog(desktop.hub.dialog.actions[row])
			break
		}
	}
	assert desktop.hub.dialog.selected >= 0
	assert !os.exists(endpoint)
	assert desktop.handle_shell_dialog('dialog.accept')
	assert !desktop.hub.dialog.share_file
	assert desktop.windows.len == 0
	assert desktop.screen_share.file_phase() == .offered
	assert os.exists(endpoint)
	desktop.idle.display_off = true
	desktop.tick_screen_share(false)
	assert desktop.screen_share.phase() == .off
	assert !os.exists(endpoint)
}

fn test_file_offer_labels_are_translated_and_renderable() {
	fonts := load_fonts()
	for language in desktop_languages {
		for key in ['tray.share.file.offer', 'tray.share.file.cancel', 'tray.share.file.waiting',
			'tray.share.file.sending', 'tray.share.file.complete', 'tray.share.file.failed',
			'tray.share.file.invalid']! {
			text := desktop_translations[language.code()][key]
			assert text.len > 0, '${language.code()} ${key} lacks a label'
			for point in text.runes() {
				if point == ` ` { continue }
				for font in fonts {
					glyph := font.glyph_for(u32(point))
					assert glyph.width > 0 && glyph.height > 0, '${language.code()} ${key} cannot render ${point}'
				}
			}
		}
	}
}
