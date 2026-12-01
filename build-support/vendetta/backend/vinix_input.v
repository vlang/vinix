// SPDX-License-Identifier: GPL-2.0-or-later
module sapp

import desktop.windowfb

struct VinixInput {
mut:
	x         f32
	y         f32
	modifiers u32
}

fn (input &VinixInput) emit(kind EventType, key KeyCode, point u32, repeat bool, button MouseButton,
	scroll_x f32, scroll_y f32) {
	event := Event{
		type:               kind
		frame_count:        frame_count()
		key_code:           key
		char_code:          point
		key_repeat:         repeat
		mouse_button:       button
		mouse_x:            input.x
		mouse_y:            input.y
		modifiers:          input.modifiers
		scroll_x:           scroll_x
		scroll_y:           scroll_y
		window_width:       C._sapp.window_width
		window_height:      C._sapp.window_height
		framebuffer_width:  C._sapp.framebuffer_width
		framebuffer_height: C._sapp.framebuffer_height
	}
	C._sapp_call_event(&event)
}

fn (mut input VinixInput) event(message &windowfb.Message) {
	match message.kind {
		.keys { input.keys(message.text()) }
		.configure { input.emit(.resized, .invalid, 0, false, .invalid, 0, 0) }
		.focus {
			if message.value == 0 { input.modifiers = 0 }
			input.emit(if message.value != 0 { .focused } else { .unfocused }, .invalid, 0, false, .invalid, 0, 0)
		}
		.motion, .button_down, .button_up, .wheel, .horizontal_wheel {
			input.x, input.y = f32(message.x), f32(message.y)
			button := match message.value {
				1 { MouseButton.left }
				2 { MouseButton.middle }
				3 { MouseButton.right }
				else { MouseButton.invalid }
			}
			kind := match message.kind {
				.motion { EventType.mouse_move }
				.button_down { EventType.mouse_down }
				.button_up { EventType.mouse_up }
				else { EventType.mouse_scroll }
			}
			if kind in [.mouse_down, .mouse_up] && button != .invalid {
				mask := u32(0x100) << u32(button)
				if kind == .mouse_down { input.modifiers |= mask } else { input.modifiers &= ~mask }
			}
			input.emit(kind, .invalid, 0, false, if kind in [.mouse_down, .mouse_up] {
				button
			} else {
				.invalid
			},
				if message.kind == .horizontal_wheel { f32(message.value) } else { 0 },
				if message.kind == .wheel { f32(message.value) } else { 0 })
		}
		else {}
	}
}

fn vinix_key_code(code int, final u8) KeyCode {
	return match final {
		`A` { .up }
		`B` { .down }
		`C` { .right }
		`D` { .left }
		`H` { .home }
		`F` { .end }
		`E` { .kp_5 }
		`P`, `Q`, `R`, `S` { unsafe { KeyCode(int(KeyCode.f1) + final - `P`) } }
		`~` {
			match code {
				2 { .insert }
				3 { .delete }
				5 { .page_up }
				6 { .page_down }
				15 { .f5 }
				17 { .f6 }
				18 { .f7 }
				19 { .f8 }
				20 { .f9 }
				21 { .f10 }
				23 { .f11 }
				24 { .f12 }
				else { .invalid }
			}
		}
		`u` {
			match code {
				8, 127 { .backspace }
				9 { .tab }
				13 { .enter }
				27 { .escape }
				32, 39, 44...57, 59, 61, 65...93, 96 { unsafe { KeyCode(code) } }
				97...122 { unsafe { KeyCode(code - 32) } }
				57428 { .kp_enter }
				57441 { .left_shift }
				57442 { .left_control }
				57443 { .left_alt }
				57444 { .left_super }
				57447 { .right_shift }
				57448 { .right_control }
				57449 { .right_alt }
				57450 { .right_super }
				else { .invalid }
			}
		}
		else { .invalid }
	}
}

fn (mut input VinixInput) keys(text string) {
	if !text.starts_with('\x1b[') || text.len < 3 {
		for point in text.runes() {
			key := vinix_key_code(int(point), `u`)
			if key != .invalid { input.emit(.key_down, key, 0, false, .invalid, 0, 0) }
			if point >= 32 && point != 127 {
				input.emit(.char, .invalid, u32(point), false, .invalid, 0, 0)
			}
			if key != .invalid { input.emit(.key_up, key, 0, false, .invalid, 0, 0) }
		}
		return
	}
	fields := text[2..text.len - 1].split(';')
	key_parts := fields[0].split(':')
	base := if key_parts.len >= 3 { key_parts[2].int() } else { key_parts[0].int() }
	key := vinix_key_code(base, text[text.len - 1])
	mut phase := 1
	if fields.len >= 2 {
		mods := fields[1].split(':')
		kitty := mods[0].int() - 1
		// Kitty sends Alt before Ctrl. Sokol numbers them the other way round.
		input.modifiers = (input.modifiers & 0x700) | u32(kitty & 9) | u32((kitty & 2) << 1) | u32((kitty & 4) >> 1)
		if mods.len >= 2 { phase = mods[1].int() }
	}
	if key != .invalid {
		input.emit(if phase == 3 { .key_up } else { .key_down }, key, 0, phase == 2, .invalid, 0, 0)
	}
	if fields.len >= 3 && phase != 3 {
		for raw in fields[2].split(':') {
			point := raw.int()
			if point >= 32 && point <= 0x10ffff && (point < 0xd800 || point > 0xdfff) {
				input.emit(.char, .invalid, u32(point), phase == 2, .invalid, 0, 0)
			}
		}
	}
}
