// Copyright (c) 2026 Alexander Medvednikov. All rights reserved.
// Use of this source code is governed by a GPL v2 license
// that can be found in the LICENSE file.

// SPDX-License-Identifier: GPL-2.0-or-later
// Settings' Graphics pane: what the desktop draws with (renderer.v).
module main

import ui2

const settings_action_renderer = 'settings.renderer.'
// One per entry of renderers.
const settings_renderer_actions = ['settings.renderer.0', 'settings.renderer.1',
	'settings.renderer.2', 'settings.renderer.3']!
const settings_renderer_restart = 'settings.renderer.restart'
const settings_renderer_label_keys = ['settings.graphics.automatic', 'settings.graphics.gfx',
	'settings.graphics.mesa', 'settings.graphics.software']!
const settings_renderer_note_keys = ['settings.graphics.automatic_note',
	'settings.graphics.gfx_note', 'settings.graphics.mesa_note', 'settings.graphics.software_note']!

// A compositor that does not know the choice cannot keep it.
fn settings_graphics_offered() bool {
	return app_compositor_extended & app_extended_renderer != 0
}

// refresh_graphics reads what the desktop draws with now.
fn (mut a SettingsApp) refresh_graphics() {
	a.graphics_initialized = true
	a.graphics_last_poll_ms = desktop_monotonic_ms()
	mut status := a.graphics_read()
	if status == a.graphics {
		status.free()
		return
	}
	a.graphics.free()
	a.graphics = status
}

fn settings_graphics_name(renderer Renderer) string {
	for index, candidate in renderers {
		if candidate == renderer {
			return tr(settings_renderer_label_keys[index])
		}
	}
	return ''
}

fn (a &SettingsApp) graphics_pane(width int) []ui2.Element {
	inner := width - 2 * settings_padding
	offered := settings_graphics_offered()
	label_width := 150
	mut out := frame_elements(renderers.len * 2 + 8)
	mut y := settings_padding
	out << settings_heading(tr('settings.graphics.heading'), y, width)
	y += 22
	out << settings_note(tr('settings.graphics.note'), y, width)
	y += 26
	for index, renderer in renderers {
		// Mesa is offered where its desktop is installed.
		available := offered && (renderer != .mesa || !a.graphics.known || a.graphics.installed)
		out << settings_power_choice(settings_renderer_actions[index], tr(settings_renderer_label_keys[index]),
			settings_padding, y, label_width, a.desktop.settings.renderer == renderer, available)
		out << ui2.label('', tr(settings_renderer_note_keys[index]), ui2.rect(f64(settings_padding +
			label_width + 12), f64(y + 6), f64(inner - label_width - 12), 16), ui2.TextStyle{
			color: body_muted
			size:  11
		})
		y += 28 + settings_row_gap
	}
	y += 6
	if !offered {
		out << settings_note(tr('settings.graphics.restart_desktop'), y, width)
		return out
	}
	if !a.graphics.known {
		out << settings_note(tr('settings.graphics.unknown'), y, width)
		return out
	}
	out << settings_label(tr('settings.graphics.now'), settings_padding, y, label_width, body_muted)
	out << settings_label(settings_graphics_name(a.graphics.active), settings_padding + label_width +
		12, y, inner - label_width - 12, body_heading)
	y += 24
	out << settings_label(tr('settings.graphics.device'), settings_padding, y, label_width, body_muted)
	out << settings_label(if a.graphics.device == 'CPU' {
		tr('settings.graphics.cpu')
	} else {
		a.graphics.device
	}, settings_padding + label_width + 12, y, inner - label_width - 12, body_heading)
	y += 30
	if a.graphics.waiting {
		out << settings_note(tr('settings.graphics.mesa_restart'), y, width)
		y += 22
		out << settings_button(settings_renderer_restart, tr('settings.graphics.restart'), ui2.rect(f64(settings_padding),
			f64(y), 170, 28), true)
	} else if a.graphics.problem != '' {
		out << settings_note(tr('settings.graphics.problem'), y, width)
		y += 18
		out << ui2.label('settings.renderer.problem', a.graphics.problem, ui2.rect(f64(settings_padding),
			f64(y), f64(inner), 16), ui2.TextStyle{
			color: files_error
			size:  11
		})
	}
	return out
}

// handle_graphics acts on a pane action and says whether it was one.
fn (mut a SettingsApp) handle_graphics(event_id string) bool {
	if !event_id.starts_with(settings_action_renderer) {
		return false
	}
	if !settings_graphics_offered() || a.desktop == unsafe { nil } {
		return true
	}
	if event_id == settings_renderer_restart {
		a.refresh_graphics()
		if a.graphics.waiting {
			a.desktop.restart_requested = true
		}
		return true
	}
	for index, action in settings_renderer_actions {
		if event_id == action {
			a.refresh_graphics()
			if renderers[index] != .mesa || !a.graphics.known || a.graphics.installed {
				a.desktop.settings.renderer = renderers[index]
			}
			return true
		}
	}
	return true
}
