// SPDX-License-Identifier: GPL-2.0-or-later
module main

import desktop.remoteshare
import ui2

struct ShareInputTestApp {
mut:
	presses   int
	releases  int
	actions   int
	keys      [16]u8
	key_count int
}

fn (mut app ShareInputTestApp) build(_ ui2.Rect) !ui2.Element {
	return ui2.screen(0, [])
}

fn (mut app ShareInputTestApp) handle(_ string) ! {
	app.actions++
}

fn (mut app ShareInputTestApp) pointer_input_enabled() bool { return true }

fn (mut app ShareInputTestApp) pointer_event(phase AppPointerPhase, _ AppPointerButton, _ int, _ int, _ int, _ int, _ int) {
	if phase == .down { app.presses++ }
	if phase == .up { app.releases++ }
}

fn (mut app ShareInputTestApp) key_input(text string) {
	for byte in text {
		app.keys[app.key_count] = byte
		app.key_count++
	}
}

fn share_input_test_desktop() Desktop {
	mut desktop := Desktop{
		running: true
		canvas:  Canvas{ width: 600, height: 400, physical_width: 1200, physical_height: 800 }
	}
	desktop.apps << ShareInputTestApp{}
	desktop.spawn('Input target', .app, 40, 40, 350, 250)
	desktop.windows[0].app_index = 0
	return desktop
}

fn test_remote_input_operates_only_app_window_and_releases_its_capture() {
	mut desktop := share_input_test_desktop()
	body := remoteshare.InputEvent{ kind: .pointer, x: 240, y: 300 }
	desktop.targets << HitTarget{
		action_id: action_start_toggle
		world:     .desktop
		x:         110
		y:         140
		width:     40
		height:    40
	}
	desktop.screen_share_pointer(remoteshare.InputEvent{ ...body, buttons: 1 })
	desktop.screen_share_pointer(body)
	assert !desktop.start_menu_open
	assert desktop.pointer_capture == 0
	assert (desktop.apps[0] as ShareInputTestApp).presses == 0

	desktop.targets[0] = HitTarget{ ...desktop.targets[0], action_id: action_screen_share_control }
	desktop.screen_share_pointer(remoteshare.InputEvent{ ...body, buttons: 1 })
	desktop.screen_share_pointer(body)
	assert desktop.tray.flyout == .none_
	assert desktop.screen_share.phase() == .off
	assert (desktop.apps[0] as ShareInputTestApp).presses == 0

	desktop.targets[0] = HitTarget{ ...desktop.targets[0], world: .application, action_id: 'test.select' }
	desktop.screen_share_pointer(remoteshare.InputEvent{ ...body, buttons: 3 })
	assert desktop.pointer_capture == desktop.windows[0].id
	assert desktop.pointer_capture_buttons == button_left | button_middle
	desktop.release_screen_share_input()
	assert desktop.pointer_capture == 0 && desktop.buttons == 0
	app := desktop.apps[0] as ShareInputTestApp
	assert app.actions == 1 && app.presses == 2 && app.releases == 2
}

fn test_remote_typing_uses_application_input_instead_of_shell_shortcuts() {
	mut desktop := share_input_test_desktop()
	desktop.screen_share_key(0xffe3, true)
	desktop.screen_share_key(`q`, true)
	assert desktop.running
	desktop.release_screen_share_input()
	desktop.screen_share_key(`q`, true)
	desktop.screen_share_key(0x010020ac, true)
	app := desktop.apps[0] as ShareInputTestApp
	assert app.keys[..app.key_count] == [u8(17), `q`, 0xe2, 0x82, 0xac]

	desktop.hub.dialog.pid = 42
	assert desktop.screen_share_input_blocked()
	desktop.hub.dialog.pid = 0
	desktop.tray.flyout = .share
	assert desktop.screen_share_input_blocked()
}
