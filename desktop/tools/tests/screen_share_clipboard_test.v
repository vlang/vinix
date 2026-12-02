// SPDX-License-Identifier: GPL-2.0-or-later
module main

import compress.zlib
import desktop.diagnosticlog
import desktop.remoteshare
import desktop.sessioncore
import desktop.sessionipc
import desktop.windowfb
import encoding.binary
import json2
import os
import ui2

fn screen_share_test_root() string {
	return os.getenv_opt('VINIX_SCREEN_SHARE_TEST_ROOT') or { os.temp_dir() }
}

fn require_screen_share_records(home string, kind diagnosticlog.Kind, count int, private_values []string) ! {
	journal := diagnosticlog.session(home)!
	summary := journal.summary(kind: kind)!
	if count == 0 {
		assert summary.events.len == 0
		return
	}
	assert summary.events == [diagnosticlog.Count{kind, count}]
	journal.scan(fn (event diagnosticlog.Event) {
		assert event.component == 'screen-share'
		assert event.pid == 0 && event.value == 0
	}, kind: kind)!
	path := home + '/.vinix-diagnostics/events.jsonl'
	assert os.lstat(path)!.mode & 0o777 == 0o600
	log := os.read_file(path)!
	exported := json2.encode(summary)
	for value in private_values {
		assert !log.contains(value) && !exported.contains(value)
	}
	for key in ['component', 'time_unix', 'uptime_ms', 'pid', 'value', 'boot_id']! {
		assert !exported.contains('"'+ key + '"')
	}
}

fn share_clipboard_test_peer(mut desktop Desktop, now i64) !&windowfb.Connection {
	base := os.join_path(screen_share_test_root(), 'vinix-clip-${os.getpid()}')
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
	base := os.join_path(screen_share_test_root(), 'vix-cliplog-${os.getpid()}')
	os.mkdir(base, mode: 0o700)!
	defer { os.rmdir_all(base) or { panic(err) } }
	mut desktop := Desktop{
		running: true
		home: os.real_path(base)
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
	require_screen_share_records(desktop.home, .screen_share_clipboard_receive_approved, 0, [])!
	assert desktop.screen_share_clipboard_action(action_screen_share_receive_text, now)
	assert !desktop.screen_share_clipboard_action(action_screen_share_receive_text, now)
	assert desktop_write_all(peer.fd, &offer[0], u64(offer.len))
	desktop.tick_screen_share(false)
	assert desktop.screen_share.clipboard_phase() == .received
	assert desktop.hub.clipboard.current.data() == 'original'
	assert desktop.hub.clipboard.count == 1
	require_screen_share_records(desktop.home, .screen_share_clipboard_receive_copied, 0, [])!

	desktop.close_tray_flyout()
	assert desktop.screen_share.clipboard_phase() == .idle
	desktop.tray.flyout = .share
	assert !desktop.screen_share_clipboard_action(action_screen_share_copy_text, now)

	assert desktop.screen_share_clipboard_action(action_screen_share_receive_text, now)
	assert desktop_write_all(peer.fd, &offer[0], u64(offer.len))
	desktop.tick_screen_share(false)
	assert desktop.screen_share_clipboard_action(action_screen_share_copy_text, now)
	assert !desktop.screen_share_clipboard_action(action_screen_share_copy_text, now)
	assert desktop.hub.clipboard.current.data() == 'é'
	assert desktop.hub.clipboard.current.sensitive
	assert desktop.clipboard.local_available && desktop.clipboard.local_length == 2
	assert desktop.hub.clipboard.count == 1
	assert desktop.hub.clipboard.history[0].data() == 'original'
	assert !desktop.screen_share_clipboard_action(action_screen_share_send_text, now)

	desktop.record_session_copy('local', C.getpid(), false)
	assert desktop.screen_share_clipboard_action(action_screen_share_send_text, now)
	assert !desktop.screen_share_clipboard_action(action_screen_share_send_text, now)
	require_screen_share_records(desktop.home, .screen_share_clipboard_send_completed, 0, [])!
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
	require_screen_share_records(desktop.home, .screen_share_clipboard_receive_approved, 3, ['original', 'local', 'é'])!
	require_screen_share_records(desktop.home, .screen_share_clipboard_send_approved, 2, ['original', 'local', 'é'])!
	require_screen_share_records(desktop.home, .screen_share_clipboard_send_cancelled, 0, [])!
	require_screen_share_records(desktop.home, .screen_share_clipboard_send_completed, 1, ['original', 'local', 'é'])!
	require_screen_share_records(desktop.home, .screen_share_clipboard_receive_copied, 1, ['original', 'local', 'é'])!
}

fn test_screen_share_extended_text_uses_local_sensitive_paste() ! {
	was_managed := desktop_managed_session
	desktop_managed_session = true
	defer { desktop_managed_session = was_managed }
	pixels := [u32(0), 0, 0, 0]!
	base := os.join_path(screen_share_test_root(), 'vix-extclip-${os.getpid()}')
	os.mkdir(base, mode: 0o700)!
	defer { os.rmdir_all(base) or { panic(err) } }
	mut desktop := Desktop{
		running: true
		home: os.real_path(base)
		canvas: Canvas{ width: 2, height: 2, physical_width: 2, physical_height: 2, stride: 2,
			pixels: unsafe { &pixels[0] } }
	}
	desktop.hub.initialized = true
	desktop.hub.clipboard = &sessioncore.Exchange{}
	now := monotonic_millis()
	mut peer := share_clipboard_test_peer(mut desktop, now)!
	defer {
		desktop.stop_screen_share()
		peer.close()
	}
	desktop.tray.flyout = .share
	desktop.record_session_copy('original', C.getpid(), false)
	encodings := [u8(2), 0, 0, 1, 0xc0, 0xa1, 0xe5, 0xce]!
	assert desktop_write_all(peer.fd, &encodings[0], u64(encodings.len))
	desktop.tick_screen_share(false)
	mut ack := [16]u8{}
	sessionipc.session_read_exact(peer.fd, &ack[0], ack.len, 100)!
	assert ack == [u8(3), 0, 0, 0, 0xff, 0xff, 0xff, 0xf8, 0x1b, 0, 0, 1, 0, 0, 0, 0]!
	capabilities := [u8(6), 0, 0, 0, 0xff, 0xff, 0xff, 0xf8, 0x1b, 0, 0, 1, 0, 0, 0, 0]!
	assert desktop_write_all(peer.fd, &capabilities[0], u64(capabilities.len))
	desktop.tick_screen_share(false)
	desktop.handle_tray_action(action_screen_share_send_text)
	desktop.tick_screen_share(false)
	mut announced := [12]u8{}
	sessionipc.session_read_exact(peer.fd, &announced[0], announced.len, 100)!
	assert announced == [u8(3), 0, 0, 0, 0xff, 0xff, 0xff, 0xfc, 0x08, 0, 0, 1]!
	assert desktop.screen_share.clipboard_send_pending()
	require_screen_share_records(desktop.home, .screen_share_clipboard_send_completed, 0, [])!
	mut controls := []ui2.Element{}
	_ = desktop.screen_share_clipboard_controls(mut controls, 12, 240)
	assert controls.any(it.id == action_screen_share_cancel_send)
	assert !controls.any(it.id == action_screen_share_send_text)
	desktop.targets << HitTarget{ action_id: action_screen_share_cancel_send, world: .desktop,
		width: 2, height: 2 }
	desktop.screen_share_pointer(remoteshare.InputEvent{ kind: .pointer, buttons: 1 })
	desktop.screen_share_pointer(remoteshare.InputEvent{ kind: .pointer })
	assert desktop.screen_share.clipboard_send_pending()
	require_screen_share_records(desktop.home, .screen_share_clipboard_send_cancelled, 0, [])!
	assert desktop.screen_share_clipboard_action(action_screen_share_receive_text, now)
	desktop.handle_tray_action(action_screen_share_cancel_send)
	desktop.handle_tray_action(action_screen_share_cancel_send)
	assert !desktop.screen_share.clipboard_send_pending()
	assert desktop.screen_share.clipboard_phase() == .waiting
	assert desktop.screen_share.phase() == .sharing
	controls.clear()
	_ = desktop.screen_share_clipboard_controls(mut controls, 12, 240)
	assert controls.any(it.id == action_screen_share_send_text)
	request := [u8(6), 0, 0, 0, 0xff, 0xff, 0xff, 0xfc, 0x02, 0, 0, 1]!
	frame_request := [u8(3), 0, 0, 0, 0, 0, 0, 2, 0, 2]!
	assert desktop_write_all(peer.fd, &request[0], u64(request.len))
	assert desktop_write_all(peer.fd, &frame_request[0], u64(frame_request.len))
	desktop.tick_screen_share(false)
	mut picture := [32]u8{}
	sessionipc.session_read_exact(peer.fd, &picture[0], picture.len, 100)!
	assert picture[0] == 0 && picture[3] == 1
	require_screen_share_records(desktop.home, .screen_share_clipboard_send_completed, 0, [])!

	assert desktop.screen_share_clipboard_action(action_screen_share_send_text, now)
	desktop.tick_screen_share(false)
	mut second_announcement := [12]u8{}
	sessionipc.session_read_exact(peer.fd, &second_announcement[0], second_announcement.len, 100)!
	assert second_announcement == announced
	require_screen_share_records(desktop.home, .screen_share_clipboard_send_completed, 0, [])!
	assert desktop_write_all(peer.fd, &request[0], u64(request.len))
	assert desktop_write_all(peer.fd, &request[0], u64(request.len))
	desktop.tick_screen_share(false)
	mut header := []u8{len: 8}
	sessionipc.session_read_exact(peer.fd, header.data, header.len, 100)!
	length := -int(i32(binary.big_endian_u32_at(header, 4)))
	assert header[0] == 3 && length > 4 && length <= 10 * 1024
	mut message := []u8{len: length}
	sessionipc.session_read_exact(peer.fd, message.data, message.len, 100)!
	assert binary.big_endian_u32_at(message, 0) == u32(0x10000001)
	assert zlib.decompress(message[4..])! == [u8(0), 0, 0, 9, `o`, `r`, `i`, `g`, `i`, `n`, `a`, `l`, 0]
	desktop.tick_screen_share(false)
	require_screen_share_records(desktop.home, .screen_share_clipboard_send_completed, 1, ['original'])!

	text := '世界 مرحبا 🌍'
	mut plain := []u8{len: 5 + text.len}
	binary.big_endian_put_u32(mut plain, u32(text.len + 1))
	unsafe { vmemcpy(&plain[4], text.str, text.len) }
	payload := zlib.compress(plain)!
	mut offer := []u8{len: 12, cap: 12 + payload.len}
	offer[0] = 6
	binary.big_endian_put_u32_at(mut offer, u32(-(payload.len + 4)), 4)
	binary.big_endian_put_u32_at(mut offer, u32(0x10000001), 8)
	offer << payload
	assert desktop_write_all(peer.fd, offer.data, u64(offer.len))
	desktop.tick_screen_share(false)
	assert desktop.hub.clipboard.current.data() == 'original'
	assert desktop.screen_share.clipboard_phase() == .received
	require_screen_share_records(desktop.home, .screen_share_clipboard_receive_copied, 0, [])!
	assert desktop.screen_share_clipboard_action(action_screen_share_copy_text, now)
	assert desktop.hub.clipboard.current.data() == text
	assert desktop.hub.clipboard.current.sensitive
	assert desktop.clipboard.local_available && desktop.clipboard.local_length == text.len
	assert desktop.hub.clipboard.count == 1
	assert desktop.hub.clipboard.history[0].data() == 'original'
	assert !desktop.screen_share_clipboard_action(action_screen_share_send_text, now)

	assert desktop.screen_share_clipboard_action(action_screen_share_receive_text, now)
	assert desktop_write_all(peer.fd, offer.data, u64(offer.len))
	desktop.tick_screen_share(false)
	assert desktop.screen_share.clipboard_phase() == .received
	peer.close()
	assert !desktop.screen_share_clipboard_action(action_screen_share_copy_text, now)
	assert desktop.screen_share.phase() == .off
	require_screen_share_records(desktop.home, .screen_share_clipboard_send_cancelled, 1, ['original', text])!
	require_screen_share_records(desktop.home, .screen_share_clipboard_send_completed, 1, ['original', text])!
	require_screen_share_records(desktop.home, .screen_share_clipboard_receive_copied, 1, ['original', text])!
}

fn test_file_offer_requires_local_selection_and_stops_with_the_share() ! {
	was_managed := desktop_managed_session
	desktop_managed_session = true
	defer { desktop_managed_session = was_managed }
	pixels := [u32(0), 0, 0, 0]!
	base := os.join_path(screen_share_test_root(), 'vinix-offer-${os.getpid()}')
	os.mkdir(base, mode: 0o700)!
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
	desktop.open_screen_share_file_dialog(.offer)
	assert desktop.hub.dialog.transfer == .none_
	desktop.tray.flyout = .share
	desktop.targets << HitTarget{
		action_id: action_screen_share_offer_file
		world: .desktop
		width: 2
		height: 2
	}
	desktop.screen_share_pointer(remoteshare.InputEvent{ kind: .pointer, buttons: 1 })
	desktop.screen_share_pointer(remoteshare.InputEvent{ kind: .pointer })
	assert desktop.hub.dialog.transfer == .none_
	endpoint := sessionipc.session_runtime_directory() + '/screen-share-file'
	desktop.open_screen_share_file_dialog(.offer)
	assert desktop.hub.dialog.transfer == .offer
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
	require_screen_share_records(desktop.home, .screen_share_file_send_approved, 0, [])!
	assert desktop.handle_shell_dialog('dialog.accept')
	assert desktop.hub.dialog.transfer == .none_
	assert desktop.windows.len == 0
	assert desktop.screen_share.file_phase() == .offered
	assert os.exists(endpoint)
	mut download := windowfb.connect(endpoint)!
	defer { download.close() }
	request := 'GET /file HTTP/1.0\r\n\r\n'
	assert desktop_write_all(download.fd, request.str, u64(request.len))
	desktop.tick_screen_share(false)
	assert desktop.screen_share.file_phase() == .sending
	desktop.handle_tray_action(action_screen_share_cancel_file)
	desktop.handle_tray_action(action_screen_share_cancel_file)
	assert desktop.screen_share.file_phase() == .idle
	assert desktop.screen_share.phase() == .sharing && !os.exists(endpoint)

	assert desktop.screen_share.offer_file(outgoing, monotonic_millis())
	mut refused := windowfb.connect(endpoint)!
	defer { refused.close() }
	invalid_request := 'GET /missing HTTP/1.0\r\n\r\n'
	assert desktop_write_all(refused.fd, invalid_request.str, u64(invalid_request.len))
	desktop.tick_screen_share(false)
	assert desktop.screen_share.file_phase() == .failed
	require_screen_share_records(desktop.home, .screen_share_file_send_completed, 0, [])!

	assert desktop.screen_share.offer_file(outgoing, monotonic_millis())
	mut receiver := windowfb.connect(endpoint)!
	defer { receiver.close() }
	assert desktop_write_all(receiver.fd, request.str, u64(request.len))
	desktop.tick_screen_share(false)
	assert desktop.screen_share.file_phase() == .sending
	require_screen_share_records(desktop.home, .screen_share_file_send_completed, 0, [])!
	desktop.tick_screen_share(false)
	assert desktop.screen_share.file_phase() == .complete
	expected := 'HTTP/1.0 200 OK\r\nConnection: close\r\nContent-Type: application/octet-stream\r\nCache-Control: no-store\r\nContent-Length: 13\r\n\r\nselected file'
	mut response := []u8{len: expected.len}
	sessionipc.session_read_exact(receiver.fd, response.data, response.len, 100)!
	assert response.bytestr() == expected
	mut byte := u8(0)
	assert desktop_read(receiver.fd, &byte, 1) == 0
	desktop.tick_screen_share(false)
	desktop.handle_tray_action(action_screen_share_cancel_file)

	assert desktop.screen_share.offer_file(outgoing, monotonic_millis())
	desktop.idle.display_off = true
	desktop.tick_screen_share(false)
	assert desktop.screen_share.phase() == .off
	assert !os.exists(endpoint)
	private_values := [outgoing, 'outgoing.bin', 'selected file']
	require_screen_share_records(desktop.home, .screen_share_file_send_approved, 1, private_values)!
	require_screen_share_records(desktop.home, .screen_share_file_send_cancelled, 1, private_values)!
	require_screen_share_records(desktop.home, .screen_share_file_send_completed, 1, private_values)!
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

fn test_incoming_file_needs_local_receive_and_save_actions() ! {
	was_managed := desktop_managed_session
	desktop_managed_session = true
	defer { desktop_managed_session = was_managed }
	assert screen_share_available()
	pixels := [u32(0), 0, 0, 0]!
	base := os.join_path(screen_share_test_root(), 'vix-up-${os.getpid()}')
	os.mkdir(base, mode: 0o700)!
	mut desktop := Desktop{
		running: true
		next_id: 1
		home: os.real_path(base)
		canvas: Canvas{ width: 2, height: 2, physical_width: 2, physical_height: 2, stride: 2,
			pixels: unsafe { &pixels[0] } }
	}
	mut rfb := share_clipboard_test_peer(mut desktop, monotonic_millis())!
	previous := os.getenv_opt('VINIX_SESSION_RUNTIME')
	os.setenv('VINIX_SESSION_RUNTIME', base, true)
	defer {
		desktop.stop_screen_share()
		rfb.close()
		if value := previous { os.setenv('VINIX_SESSION_RUNTIME', value, true) }
		else { os.unsetenv('VINIX_SESSION_RUNTIME') }
		os.rmdir_all(base) or { panic(err) }
	}
	endpoint := sessionipc.session_runtime_directory() + '/screen-share-upload'
	desktop.handle_tray_action(action_screen_share_receive_file)
	assert !os.exists(endpoint)
	desktop.tray.flyout = .share
	desktop.open_screen_share_file_dialog(.receive)
	assert desktop.hub.dialog.transfer == .none_
	desktop.targets << HitTarget{
		action_id: action_screen_share_receive_file
		world: .desktop
		width: 2
		height: 2
	}
	desktop.screen_share_pointer(remoteshare.InputEvent{ kind: .pointer, buttons: 1 })
	desktop.screen_share_pointer(remoteshare.InputEvent{ kind: .pointer })
	assert desktop.screen_share.upload_phase() == .idle
	require_screen_share_records(desktop.home, .screen_share_file_receive_approved, 0, [])!

	desktop.handle_tray_action(action_screen_share_receive_file)
	assert desktop.screen_share.upload_phase() == .waiting
	desktop.handle_tray_action(action_screen_share_receive_file)
	mut upload := windowfb.connect(endpoint)!
	payload := 'x\x00private-upload-content'
	packet := 'POST /file HTTP/1.0\r\nContent-Disposition: attachment; filename=remote.bin\r\nContent-Length: ${payload.len}\r\n\r\n${payload}'
	assert desktop_write_all(upload.fd, packet.str, u64(packet.len))
	desktop.tick_screen_share(false)
	desktop.tick_screen_share(false)
	upload.close()
	assert desktop.screen_share.upload_phase() == .ready
	assert !os.exists(endpoint)
	assert !os.exists(base + '/remote.bin')
	assert desktop.windows.len == 0
	desktop.screen_share_upload_action(action_screen_share_save_upload, monotonic_millis())
	assert desktop.hub.dialog.transfer == .receive
	assert desktop.hub.dialog.filename.len == 0
	assert desktop.windows.len == 1
	assert desktop.shell_dialog_keys('local.bin')
	assert !os.exists(base + '/local.bin')
	os.write_file(base + '/local.bin', 'existing file')!
	assert desktop.handle_shell_dialog('dialog.accept')
	assert os.read_file(base + '/local.bin')! == 'existing file'
	assert desktop.hub.dialog.transfer == .receive
	assert desktop.screen_share.upload_phase() == .ready
	require_screen_share_records(desktop.home, .screen_share_file_receive_saved, 0, [])!
	desktop.hub.dialog.filename.set('saved.bin')!
	assert desktop.shell_dialog_keys('\n')
	assert os.read_file(base + '/saved.bin')! == payload
	assert desktop.screen_share.upload_phase() == .saved
	assert desktop.hub.dialog.transfer == .none_
	desktop.tick_screen_share(false)
	assert desktop.handle_shell_dialog('dialog.accept')
	desktop.handle_tray_action(action_screen_share_cancel_upload)
	require_screen_share_records(desktop.home, .screen_share_file_receive_cancelled, 0, [])!

	desktop.screen_share_upload_action(action_screen_share_receive_file, monotonic_millis())
	mut second := windowfb.connect(endpoint)!
	assert desktop_write_all(second.fd, packet.str, u64(packet.len))
	desktop.tick_screen_share(false)
	desktop.tick_screen_share(false)
	second.close()
	assert desktop.screen_share.upload_phase() == .ready
	desktop.handle_tray_action(action_screen_share_cancel_upload)
	desktop.handle_tray_action(action_screen_share_cancel_upload)
	assert desktop.screen_share.upload_phase() == .idle
	assert desktop.screen_share.phase() == .sharing && !os.exists(base + '/remote.bin')

	desktop.screen_share_upload_action(action_screen_share_receive_file, monotonic_millis())
	mut third := windowfb.connect(endpoint)!
	assert desktop_write_all(third.fd, packet.str, u64(packet.len))
	desktop.tick_screen_share(false)
	desktop.tick_screen_share(false)
	third.close()
	assert desktop.screen_share.upload_phase() == .ready
	desktop.screen_share_upload_action(action_screen_share_save_upload, monotonic_millis())
	assert desktop.hub.dialog.transfer == .receive
	desktop.idle.display_off = true
	desktop.tick_screen_share(false)
	assert desktop.hub.dialog.transfer == .none_
	assert desktop.screen_share.phase() == .off
	assert desktop.screen_share.upload_phase() == .idle
	private_values := ['remote.bin', 'local.bin', 'saved.bin', 'existing file', 'private-upload-content']
	require_screen_share_records(desktop.home, .screen_share_file_receive_approved, 3, private_values)!
	require_screen_share_records(desktop.home, .screen_share_file_receive_cancelled, 1, private_values)!
	require_screen_share_records(desktop.home, .screen_share_file_receive_saved, 1, private_values)!
}

fn test_incoming_file_labels_are_translated_and_renderable() {
	fonts := load_fonts()
	mut missing := []string{}
	for language in desktop_languages {
		for key in ['tray.share.upload.receive', 'tray.share.upload.cancel', 'tray.share.upload.waiting',
			'tray.share.upload.ready', 'tray.share.upload.save', 'tray.share.upload.invalid',
			'tray.share.upload.failed', 'tray.share.upload.saved', action_screen_share_allow_audio,
			action_screen_share_cancel_audio, action_screen_share_cancel_send, 'tray.share.audio.waiting',
			'tray.share.audio.playing',
			'tray.share.audio.complete', 'tray.share.audio.failed']! {
			text := desktop_translations[language.code()][key]
			assert text.len > 0, '${language.code()} ${key} lacks a label'
			for point in text.runes() {
				if point == ` ` { continue }
				for font in fonts {
					glyph := font.glyph_for(u32(point))
					if glyph.width <= 0 || glyph.height <= 0 {
						missing << '${language.code()} ${key} cannot render ${point}'
						break
					}
				}
			}
		}
	}
	assert missing.len == 0, missing.join(', ')
}

fn test_audio_clip_needs_local_panel_action_and_revokes_on_close() ! {
	was_managed := desktop_managed_session
	desktop_managed_session = true
	defer { desktop_managed_session = was_managed }
	assert screen_share_available()
	pixels := [u32(0), 0, 0, 0]!
	base := os.join_path(screen_share_test_root(), 'vix-audio-${os.getpid()}')
	os.mkdir(base, mode: 0o700)!
	mut desktop := Desktop{
		running: true
		home: os.real_path(base)
		canvas: Canvas{ width: 2, height: 2, physical_width: 2, physical_height: 2, stride: 2,
			pixels: unsafe { &pixels[0] } }
	}
	mut rfb := share_clipboard_test_peer(mut desktop, monotonic_millis())!
	previous := os.getenv_opt('VINIX_SESSION_RUNTIME')
	os.setenv('VINIX_SESSION_RUNTIME', base, true)
	defer {
		desktop.stop_screen_share()
		rfb.close()
		if value := previous { os.setenv('VINIX_SESSION_RUNTIME', value, true) }
		else { os.unsetenv('VINIX_SESSION_RUNTIME') }
		os.rmdir_all(base) or { panic(err) }
	}
	endpoint := sessionipc.session_runtime_directory() + '/screen-share-audio'
	desktop.handle_tray_action(action_screen_share_allow_audio)
	assert !os.exists(endpoint)
	desktop.tray.flyout = .share
	desktop.targets << HitTarget{
		action_id: action_screen_share_allow_audio
		world: .desktop
		width: 2
		height: 2
	}
	desktop.screen_share_pointer(remoteshare.InputEvent{ kind: .pointer, buttons: 1 })
	desktop.screen_share_pointer(remoteshare.InputEvent{ kind: .pointer })
	assert desktop.screen_share.audio_phase() == .idle
	require_screen_share_records(desktop.home, .screen_share_audio_receive_approved, 0, [])!
	desktop.handle_tray_action(action_screen_share_allow_audio)
	assert desktop.screen_share.audio_phase() == .waiting
	desktop.handle_tray_action(action_screen_share_allow_audio)
	assert os.exists(endpoint)
	desktop.handle_tray_action(action_screen_share_cancel_audio)
	desktop.handle_tray_action(action_screen_share_cancel_audio)
	assert desktop.screen_share.audio_phase() == .idle
	assert !os.exists(endpoint)
	desktop.handle_tray_action(action_screen_share_allow_audio)
	desktop.close_tray_flyout()
	assert desktop.screen_share.audio_phase() == .idle
	assert !os.exists(endpoint)
	desktop.tray.flyout = .share
	desktop.handle_tray_action(action_screen_share_allow_audio)
	desktop.idle.display_off = true
	desktop.tick_screen_share(false)
	assert desktop.screen_share.phase() == .off
	assert desktop.screen_share.audio_phase() == .idle
	assert !os.exists(endpoint)
	require_screen_share_records(desktop.home, .screen_share_audio_receive_approved, 3, ['screen-share-audio'])!
	require_screen_share_records(desktop.home, .screen_share_audio_receive_cancelled, 1, ['screen-share-audio'])!
	require_screen_share_records(desktop.home, .screen_share_audio_playback_completed, 0, [])!
}
