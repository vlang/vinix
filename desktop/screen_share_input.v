// SPDX-License-Identifier: GPL-2.0-or-later
module main

import desktop.remoteshare

const share_pointer_buttons = u8(7)
const share_pointer_map = [button_left, button_middle, button_right]!
const share_app_buttons = [AppPointerButton.left, .middle, .right]!

struct ScreenShareInput {
mut:
	modifiers              u8
	buttons                u8
	wait_for_local_release bool
}

fn (mut d Desktop) release_screen_share_input() {
	if d.screen_share_input.buttons & share_pointer_buttons != 0 {
		for index, button in share_app_buttons {
			if d.screen_share_input.buttons & (u8(1) << index) != 0 {
				d.forward_pointer_to_app(d.pointer_x, d.pointer_y, .up, button, 0)
			}
		}
		// Cancel desktop drag state without running a click or placement action.
		d.buttons = 0
		d.pointer_capture = 0
		d.pointer_capture_buttons = 0
		d.chrome_pointer_capture = false
		d.drag = Drag{}
		d.drag_damage = DamageRect{}
	}
	d.screen_share_input = ScreenShareInput{}
}

fn (mut d Desktop) revoke_screen_share_control() {
	if !d.screen_share.controlling() { return }
	d.screen_share.revoke_control()
	d.release_screen_share_input()
	d.dirty = true
	d.report_screen_share_change()
}

fn (d &Desktop) screen_share_input_blocked() bool {
	return !d.running || d.idle.display_off || d.idle.sleep_requested || d.hub.dialog.pid > 0
		|| d.window_overlay_active() || d.start_menu_open || d.tray.flyout != .none_
}

fn (d &Desktop) screen_share_window_at(x int, y int) ?int {
	for index := d.windows.len - 1; index >= 0; index-- {
		window := &d.windows[index]
		if window.workspace != d.current_workspace || window.minimized || x < window.x || y < window.y
			|| x >= window.x + window.width || y >= window.y + window.height {
			continue
		}
		if window.page != .app || window.recovery || window.app_index < 0 { return none }
		return index
	}
	return none
}

fn screen_share_window_chrome(window &Window, action string) bool {
	return action in [window.id_titlebar, window.id_close, window.id_minimize, window.id_maximize,
		window.id_resize, window.id_resize_sw, window.id_resize_nw, window.id_resize_ne,
		window.id_resize_n, window.id_resize_s, window.id_resize_e, window.id_resize_w]!
}

fn (mut d Desktop) screen_share_primary_down(x int, y int, action string, world ActionWorld) {
	if world == .desktop && taskbar_entry_action(action) {
		for window in d.windows {
			if action == window.id_task && window.page == .app && !window.recovery {
				d.activate(window.id)
				return
			}
		}
		return
	}
	index := d.screen_share_window_at(x, y) or { return }
	window := &d.windows[index]
	if world == .desktop && screen_share_window_chrome(window, action) {
		d.on_pointer_down(x, y)
		return
	}
	if world == .application && d.handle_client_window_action(action, x, y) { return }
	if world == .application || action == '' || action == window.id_body {
		d.forward_pointer_to_app(x, y, .down, .left, 0)
	}
	if world == .application {
		// Application selectors go only to the visible application. The normal
		// physical click path also grants a local gesture to the session broker.
		d.forward_to_app(x, y, action)
	}
}

fn (mut d Desktop) screen_share_pointer(event remoteshare.InputEvent) {
	x := event.x * d.canvas.width / d.canvas.physical_width
	y := event.y * d.canvas.height / d.canvas.physical_height
	previous := d.screen_share_input.buttons
	d.screen_share_input.buttons = event.buttons
	d.buttons = 0
	for index, mask in share_pointer_map {
		if event.buttons & (u8(1) << index) != 0 { d.buttons |= mask }
	}
	pressed := event.buttons & ~previous
	released := previous & ~event.buttons
	action, world := d.hit_action_world(x, y)
	body := d.screen_share_body(x, y, action, world)
	d.pointer_present = true
	if body || d.pointer_capture != 0 || d.drag.kind != .none_ {
		d.on_pointer_move(x, y)
	} else {
		d.pointer_x = x
		d.pointer_y = y
		d.set_hover('')
	}
	d.dirty = true
	if pressed & 1 != 0 { d.screen_share_primary_down(x, y, action, world) }
	for index, button in share_app_buttons {
		bit := u8(1) << index
		if released & bit != 0 { d.forward_pointer_to_app(x, y, .up, button, 0) }
		if index != 0 && pressed & bit != 0 && body {
			d.forward_pointer_to_app(x, y, .down, button, 0)
		}
	}
	if released & 1 != 0 { d.chrome_pointer_capture = false }
	if body {
		scroll := int(pressed >> 3 & 1) - int(pressed >> 4 & 1)
		if scroll != 0 { d.on_app_pointer_scroll(x, y, scroll) }
		horizontal := int(pressed >> 6 & 1) - int(pressed >> 5 & 1)
		if horizontal != 0 { d.on_app_pointer_horizontal_scroll(x, y, horizontal) }
	}
}

fn (d &Desktop) screen_share_body(x int, y int, action string, world ActionWorld) bool {
	index := d.screen_share_window_at(x, y) or { return false }
	return world == .application || action == '' || action == d.windows[index].id_body
}

fn share_modifier(key u32) u8 {
	return match key {
		0xffe1 { u8(1) }
		0xffe2 { u8(2) }
		0xffe9 { u8(4) }
		0xffea { u8(8) }
		0xffe3 { u8(16) }
		0xffe4 { u8(32) }
		else { u8(0) }
	}
}

fn share_linux_key(key u32) int {
	return match key {
		0xff1b { 1 } // Escape
		0xff08 { 14 } // BackSpace
		0xff09, 0xfe20 { 15 } // Tab and ISO Left Tab
		0xff0d, 0xff8d { 28 } // Return and keypad Enter
		0xff50, 0xff95 { 102 }
		0xff52, 0xff97 { 103 }
		0xff55, 0xff9a { 104 }
		0xff51, 0xff96 { 105 }
		0xff53, 0xff98 { 106 }
		0xff57, 0xff9c { 107 }
		0xff54, 0xff99 { 108 }
		0xff56, 0xff9b { 109 }
		0xff63, 0xff9e { 110 }
		0xffff, 0xff9f { 111 }
		0xffbe...0xffc7 { int(key) - 0xffbe + 59 }
		0xffc8...0xffc9 { int(key) - 0xffc8 + 87 }
		else { 0 }
	}
}

fn share_unicode(key u32) int {
	return match key {
		0x20...0x7e, 0xa0...0xff { int(key) }
		0xffb0...0xffb9 { int(key) - 0xffb0 + int(`0`) }
		0xffaa { int(`*`) }
		0xffab { int(`+`) }
		0xffad { int(`-`) }
		0xffae { int(`.`) }
		0xffaf { int(`/`) }
		else {
			if key >= 0x010000a0 && key <= 0x0110ffff && (key < 0x0100d800 || key >= 0x0100e000) {
				int(key & 0x00ffffff)
			} else {
				0
			}
		}
	}
}

fn share_ascii_key(point int) int {
	if point == ` ` { return 57 }
	for index, key in physical_layout_keys {
		if point == int(keymap_us_lower[index]) || point == int(keymap_us_upper[index]) {
			return key
		}
	}
	return 0
}

fn (mut d Desktop) send_screen_share_stroke(id int, key int, modifiers int, text string) bool {
	// X11 keysyms identify the viewer's resolved symbol. The US lookup is
	// only for the compatibility key code and never remaps the viewer's text.
	// Finish each stroke even if the connection drops while the key is held.
	if !d.send_framebuffer_key(id, key, modifiers, 1, .us, text) { return false }
	d.send_framebuffer_key(id, key, modifiers, 0, .us, '')
	return true
}

fn (mut d Desktop) screen_share_key(key u32, down bool) {
	modifier := share_modifier(key)
	if modifier != 0 {
		if down {
			d.screen_share_input.modifiers |= modifier
		} else {
			d.screen_share_input.modifiers &= ~modifier
		}
		return
	}
	if !down { return }
	index := d.window_index(d.focus) or { return }
	window := &d.windows[index]
	if window.page != .app || window.recovery || !d.focused_app_takes_keys() { return }
	held := d.screen_share_input.modifiers
	modifiers := (if held & 3 != 0 || key == 0xfe20 { 1 } else { 0 }) |
		(if held & 12 != 0 { 2 } else { 0 }) | (if held & 48 != 0 { 4 } else { 0 })
	physical := share_linux_key(key)
	if physical > 0 {
		if d.send_screen_share_stroke(window.id, physical, modifiers, '') { return }
		encoded := legacy_physical_key(physical, modifiers, 1)
		if encoded.length > 0 { d.send_keys_to_focused(encoded.text()) }
		return
	}
	point := share_unicode(key)
	if point == 0 { return }
	if modifiers & 6 != 0 {
		ascii := share_ascii_key(point)
		if ascii > 0 && d.focused_kitty_window() {
			text := rune(point).str()
			d.send_screen_share_stroke(window.id, ascii, modifiers, text)
			unsafe { text.free() }
			return
		}
	}
	if modifiers & 4 != 0 {
		if point == int(` `) {
			d.send_keys_to_focused('\x00')
		} else if (point >= `a` && point <= `z`) || (point >= `@` && point <= `_`) {
			mut encoded := KeyEncoding{}
			if modifiers & 2 != 0 { encoded.byte(27) }
			encoded.byte(u8(point & 31))
			d.send_keys_to_focused(encoded.text())
		}
		return
	}
	text := rune(point).str()
	defer { unsafe { text.free() } }
	if modifiers & 2 != 0 && !d.focused_kitty_window() {
		mut encoded := KeyEncoding{}
		encoded.byte(27)
		for byte in text { encoded.byte(byte) }
		d.send_keys_to_focused(encoded.text())
	} else {
		d.send_keys_to_focused(text)
	}
}
