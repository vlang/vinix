// SPDX-License-Identifier: GPL-2.0-or-later
module main

import math
import ui2

const settings_category_top = 56
const settings_category_height = 28
const settings_category_pitch = settings_category_height + 1
const settings_category_scrollbar_width = 8

fn settings_category_visible_rows(height int) int {
	return math.min(settings_sidebar_categories.len, math.max(0, (height - settings_category_top + 1) / settings_category_pitch))
}

fn (mut a SettingsApp) category_rows(height int) []ui2.Element {
	visible := settings_category_visible_rows(height)
	total := settings_sidebar_categories.len
	mut rows := frame_elements(visible + 2)
	rows << a.search_field()
	if visible == 0 {
		return rows
	}
	maximum := total - visible
	a.category_offset = math.min(a.category_offset, maximum)
	if a.category_reveal {
		index := settings_sidebar_categories.index(a.category)
		a.category_offset = math.max(index - visible + 1, math.min(index, a.category_offset))
		a.category_reveal = false
	}
	row_width := if maximum > 0 {
		settings_sidebar_width - settings_category_scrollbar_width
	} else {
		settings_sidebar_width
	}
	for row in 0 .. visible {
		category := settings_sidebar_categories[a.category_offset + row]
		selected := category == a.category
		y := settings_category_top + row * settings_category_pitch
		label := ui2.label('', category.title(), ui2.rect(18, 0, f64(row_width - 24), settings_category_height), ui2.TextStyle{
			color: if selected { body_heading } else { body_text }
			size:  13
			bold:  selected
		})
		rows << ui2.clickable_view(settings_category_actions[settings_categories.index(category)],
			ui2.rect(0, f64(y), f64(row_width), settings_category_height), ui2.BoxStyle{
				bg:          settings_category_selected
				transparent: !selected
			}, frame_child(label))
	}
	if maximum > 0 {
		track := visible * settings_category_pitch - 1
		position, thumb := files_scroll_thumb(track, visible, total, a.category_offset)
		rows << ui2.view('settings.categories.scrollbar',
			ui2.rect(f64(row_width), settings_category_top, settings_category_scrollbar_width, f64(track)),
			ui2.BoxStyle{ bg: body_rule, radius: 4 }, frame_child(ui2.view('',
				ui2.rect(1, f64(position), 6, f64(thumb)), ui2.BoxStyle{ bg: body_muted, radius: 3 }, [])))
	}
	return rows
}

fn (a &SettingsApp) pointer_input_enabled() bool {
	return true
}

fn (a &SettingsApp) pointer_moves_matter() bool {
	return a.category_scroll_grab >= 0
}

fn (mut a SettingsApp) pointer_event(phase AppPointerPhase, button AppPointerButton, scroll int,
	x int, y int, _ int, height int) {
	if button == .left {
		a.category_scroll_grab = -1
	}
	visible := settings_category_visible_rows(height)
	maximum := settings_sidebar_categories.len - visible
	if visible == 0 || maximum == 0 {
		return
	}
	local_y := y - settings_category_top
	in_sidebar := x >= 0 && x < settings_sidebar_width && local_y >= 0 && y < height
	if phase == .scroll && in_sidebar {
		step := math.min(3, visible)
		a.category_offset = int(math.min(i64(maximum), math.max(i64(0), i64(a.category_offset) - i64(scroll) * step)))
		return
	}
	track := visible * settings_category_pitch - 1
	pressing_track := phase == .down && button == .left && in_sidebar
		&& x >= settings_sidebar_width - settings_category_scrollbar_width && local_y < track
	if !pressing_track && (phase != .move || !a.pointer_moves_matter()) {
		return
	}
	position, thumb := files_scroll_thumb(track, visible, settings_sidebar_categories.len, a.category_offset)
	if pressing_track {
		if local_y >= position && local_y < position + thumb {
			a.category_scroll_grab = local_y - position
			return
		}
		a.category_scroll_grab = thumb / 2
	}
	travel := track - thumb
	if travel > 0 {
		thumb_y := math.max(0, math.min(travel, local_y - a.category_scroll_grab))
		a.category_offset = (thumb_y * maximum + travel / 2) / travel
	}
}
