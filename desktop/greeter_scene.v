// SPDX-License-Identifier: GPL-2.0-or-later
module main

import ui2

const greeter_backdrop_id = 'greeter.backdrop'
const greeter_backdrop_top = u32(0x293d5a)
const greeter_backdrop_bottom = u32(0x101726)
const greeter_ink = u32(0xf4f7ff)
const greeter_muted = u32(0xc4d0e2)
const greeter_error = u32(0xffb6bc)
const greeter_focus = u32(0xa7c9ff)
const greeter_arrow_width = 28

struct GreeterLayout {
	width      int
	height     int
	compact    bool
	avatar     int
	tile_width int
	slots      int
}

fn greeter_layout(canvas_width int, canvas_height int) GreeterLayout {
	width := terminal_clamp(canvas_width - 24, 1, 600)
	height := terminal_clamp(canvas_height - 24, 1, 320)
	tile_width := if width < 360 { 104 } else { 128 }
	return GreeterLayout{
		width:      width
		height:     height
		compact:    height < 300
		avatar:     if height < 210 {
			30
		} else if height < 300 {
			46
		} else {
			70
		}
		tile_width: tile_width
		slots:      terminal_clamp((width - 2 * greeter_arrow_width) / tile_width, 1, 4)
	}
}

fn greeter_label(id string, text string, frame ui2.Rect, color u32, size f64, bold bool) ui2.Element {
	return ui2.label(id, text, frame, ui2.TextStyle{ color: color, size: size, bold: bold, align: .center })
}

fn greeter_button(action string, text string, frame ui2.Rect, background u32, foreground u32, enabled bool) ui2.Element {
	button := ui2.button(action, text, frame, ui2.BoxStyle{ bg: background, radius: 8 },
		ui2.TextStyle{ color: foreground, size: 13, bold: true, align: .center })
	return ui2.Element{ ...button, enabled: enabled }
}

fn greeter_field(action string, display []u8, placeholder string, frame ui2.Rect, focused bool, hovered bool, enabled bool) ui2.Element {
	text := if display.len > 0 { registration_text(display) } else { placeholder }
	mut contents := frame_elements(1)
	contents << ui2.label('', text, ui2.rect(12, 0, frame.width - 24, frame.height - 2),
		ui2.TextStyle{ color: if display.len > 0 { greeter_ink } else { greeter_muted }, size: 13 })
	mut border := frame_elements(1)
	border << ui2.view('', ui2.rect(1, 1, frame.width - 2, frame.height - 2),
		ui2.BoxStyle{ bg: 0x192639, radius: 7 }, contents)
	field := ui2.clickable_view(action, frame, ui2.BoxStyle{
		bg:     if focused {
			greeter_focus
		} else if hovered && enabled {
			0x7289aa
		} else {
			0x4c607c
		}
		radius: 8
	}, border)
	return ui2.Element{ ...field, enabled: enabled }
}

fn greeter_tile(account &GreeterAccount, frame ui2.Rect, avatar int, selected bool, hovered bool, enabled bool) ui2.Element {
	avatar_x := (frame.width - f64(avatar)) / 2
	mut initials := frame_elements(1)
	initials << greeter_label('greeter.initials', account.initials,
		ui2.rect(0, 0, f64(avatar - 4), f64(avatar - 4)), greeter_ink, if avatar < 70 {
			16
		} else {
			24
		}, true)
	mut ring := frame_elements(1)
	ring << ui2.view('', ui2.rect(2, 2, f64(avatar - 4), f64(avatar - 4)),
		ui2.BoxStyle{ bg: account.color, radius: f64((avatar - 4) / 2) }, initials)
	mut children := frame_elements(3)
	children << ui2.view('greeter.avatar', ui2.rect(avatar_x, 4, f64(avatar), f64(avatar)),
		ui2.BoxStyle{ bg: if selected { greeter_focus } else { 0x566b8a }, radius: f64(avatar / 2) }, ring)
	children << greeter_label('greeter.account_name', account.label,
		ui2.rect(4, f64(avatar + 6), frame.width - 8, 17), greeter_ink, 13, selected)
	if account.label != account.name {
		children << greeter_label('greeter.username', account.name,
			ui2.rect(4, f64(avatar + 23), frame.width - 8, 14), greeter_muted, 10, false)
	}
	tile := ui2.clickable_view(account.action, frame,
		ui2.BoxStyle{
			bg:          if selected { 0x344a68 } else { 0x2c405b }
			radius:      12
			transparent: !selected && !hovered
		}, children)
	return ui2.Element{ ...tile, enabled: enabled }
}

fn (state &GreeterState) account_picker(mut children []ui2.Element, layout GreeterLayout, hover string, enabled bool) {
	start := state.selected / layout.slots * layout.slots
	count := terminal_clamp(state.accounts.len - start, 1, layout.slots)
	x := (layout.width - count * layout.tile_width) / 2
	y := if layout.avatar == 30 {
		25
	} else if layout.compact {
		30
	} else {
		55
	}
	for i in 0 .. count {
		index := start + i
		account := unsafe { &state.accounts[index] }
		frame := ui2.rect(f64(x + i * layout.tile_width), f64(y), f64(layout.tile_width), f64(layout.avatar + 39))
		children << greeter_tile(account, frame, layout.avatar,
			index == state.selected, enabled && hover == account.action, enabled)
	}
	arrow_y := y + 4 + (layout.avatar - 28) / 2
	if start > 0 {
		children << greeter_button(action_greeter_previous, '←', ui2.rect(0, f64(arrow_y), greeter_arrow_width, 28),
			if hover == action_greeter_previous && enabled { 0x465c7d } else { 0x2d405d }, greeter_ink, enabled)
	}
	if start + count < state.accounts.len {
		children << greeter_button(action_greeter_next, '→',
			ui2.rect(f64(layout.width - greeter_arrow_width), f64(arrow_y), greeter_arrow_width, 28),
			if hover == action_greeter_next && enabled { 0x465c7d } else { 0x2d405d }, greeter_ink, enabled)
	}
}

fn (state &GreeterState) element(d &Desktop) ui2.Element {
	layout := greeter_layout(d.canvas.width, d.canvas.height)
	manual := state.selected < 0
	enabled := !state.busy && !state.accepted && !state.failed && state.retry_at == 0
	field_height := if layout.avatar == 30 {
		28
	} else if layout.compact {
		34
	} else {
		40
	}
	form_bottom := if layout.avatar == 30 {
		54
	} else if layout.compact {
		60
	} else {
		95
	}
	field_y := layout.height - form_bottom - field_height
	form_width := terminal_clamp(layout.width - 16, 1, 344)
	form_x := (layout.width - form_width) / 2
	button_width := if layout.compact { 74 } else { 84 }
	mut children := frame_elements(13)
	children << greeter_label('greeter.title', 'Sign in to Vinix',
		ui2.rect(0, 0, f64(layout.width), if layout.compact { 26 } else { 38 }), greeter_ink,
		if layout.compact { 18 } else { 26 }, true)
	if manual {
		children << greeter_field(action_greeter_name, state.name_display, 'Login name',
			ui2.rect(f64(form_x), f64(field_y - field_height - 8), f64(form_width), f64(field_height)),
			enabled && !state.password_focus, d.hover == action_greeter_name, enabled)
	} else {
		state.account_picker(mut children, layout, d.hover, enabled)
	}
	children << greeter_field(action_greeter_password, state.mask, 'Password',
		ui2.rect(f64(form_x), f64(field_y), f64(form_width - button_width - 8), f64(field_height)),
		enabled && state.password_focus, d.hover == action_greeter_password, enabled)
	children << greeter_button(action_greeter_login, 'Sign in',
		ui2.rect(f64(form_x + form_width - button_width), f64(field_y), f64(button_width), f64(field_height)),
		if !enabled {
			0x435675
		} else if d.hover == action_greeter_login {
			0xc7dbff
		} else {
			greeter_focus
		},
		if enabled { 0x122139 } else { greeter_muted }, enabled)
	if state.message.len > 0 {
		children << greeter_label('greeter.message', state.message,
			ui2.rect(4, f64(field_y + field_height + 4), f64(layout.width - 8), 22),
			if state.busy || state.accepted { greeter_muted } else { greeter_error },
			if layout.compact { 11 } else { 12 }, false)
	}
	if state.accounts.len > 0 {
		action := if manual { action_greeter_accounts } else { action_greeter_manual }
		link_focused := !manual && !state.password_focus
		link := ui2.button(action, if manual { 'Back to accounts' } else { 'Other account' },
			ui2.rect(f64((layout.width - 142) / 2), f64(layout.height - 28), 142, 28),
			ui2.BoxStyle{ bg: 0x344a68, radius: 8, transparent: !enabled || (!link_focused && d.hover != action) },
			ui2.TextStyle{ color: greeter_muted, size: 12, align: .center })
		children << ui2.Element{ ...link, enabled: enabled }
	}
	mut screen := frame_elements(1)
	screen << ui2.view('greeter.window', ui2.rect(f64((d.canvas.width - layout.width) / 2),
		f64((d.canvas.height - layout.height) / 2), f64(layout.width), f64(layout.height)),
		ui2.BoxStyle{ transparent: true }, children)
	return ui2.view(greeter_backdrop_id, ui2.rect(0, 0, f64(d.canvas.width), f64(d.canvas.height)),
		ui2.BoxStyle{ transparent: true }, screen)
}
