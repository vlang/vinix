// Copyright (c) 2026 Alexander Medvednikov. All rights reserved.
// Use of this source code is governed by a GPL v2 license
// that can be found in the LICENSE file.

// SPDX-License-Identifier: GPL-2.0-or-later
// Settings' Mouse & trackpad pane: how fast the pointer moves. The kernel
// applies the speed (pointer_client.v); the desktop saves it and puts it back
// when it starts.
module main

import ui2

const settings_action_pointer_speed = 'settings.pointer.speed.'
// One per entry of pointer_speed_choices, with its label beside it.
const settings_pointer_speed_actions = ['settings.pointer.speed.0', 'settings.pointer.speed.1',
	'settings.pointer.speed.2', 'settings.pointer.speed.3', 'settings.pointer.speed.4',
	'settings.pointer.speed.5', 'settings.pointer.speed.6']!
const settings_pointer_speed_labels = ['50%', '75%', '100%', '150%', '200%', '300%', '400%']!

// refresh_pointer asks the kernel for the speed it applies now.
fn (mut a SettingsApp) refresh_pointer() {
	a.pointer_failed = false
	if speed := a.pointer_read() {
		a.pointer_known = true
		a.pointer_speed = speed
	} else {
		a.pointer_known = false
	}
}

// A desktop that does not know the speed cannot save it; one that does not
// exist behind this window has nowhere to save it either.
fn (a &SettingsApp) pointer_speed_settable() bool {
	return a.pointer_known && a.desktop != unsafe { nil }
		&& app_compositor_extended & app_extended_pointer_speed != 0
}

fn (a &SettingsApp) pointer_pane(width int) []ui2.Element {
	inner := width - 2 * settings_padding
	gap := 6
	cell := (inner - (pointer_speed_choices.len - 1) * gap) / pointer_speed_choices.len
	settable := a.pointer_speed_settable()
	mut out := frame_elements(pointer_speed_choices.len + 5)
	mut y := settings_padding
	out << settings_heading(tr('settings.pointer.speed'), y, width)
	y += 22
	out << settings_note(tr('settings.pointer.speed_note'), y, width)
	y += 22
	for index, choice in pointer_speed_choices {
		out << settings_power_choice(settings_pointer_speed_actions[index], settings_pointer_speed_labels[index],
			settings_padding + index * (cell + gap), y, cell, a.pointer_known
			&& a.pointer_speed == choice, settable)
	}
	y += 28 + settings_row_gap
	if !a.pointer_known {
		out << settings_note(tr('settings.pointer.unavailable'), y, width)
	} else if a.pointer_failed {
		out << settings_note(tr('settings.pointer.failed'), y, width)
	} else if !settable {
		out << settings_note(tr('settings.pointer.restart'), y, width)
	} else {
		out << settings_note(tr('settings.pointer.tablet_note'), y, width)
	}
	return out
}

// handle_pointer acts on a pane action and says whether it was one. What the
// kernel answers afterwards is what is shown, and what is saved.
fn (mut a SettingsApp) handle_pointer(event_id string) bool {
	if !event_id.starts_with(settings_action_pointer_speed) {
		return false
	}
	for index, action in settings_pointer_speed_actions {
		if event_id != action {
			continue
		}
		a.refresh_pointer()
		if !a.pointer_speed_settable() {
			return true
		}
		wanted := pointer_speed_choices[index]
		ok := a.pointer_set(wanted)
		a.refresh_pointer()
		a.pointer_failed = !ok
		if ok && a.pointer_known && a.pointer_speed == wanted {
			a.desktop.settings.pointer_speed = wanted
		}
		return true
	}
	return true
}
