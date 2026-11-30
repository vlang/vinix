// SPDX-License-Identifier: GPL-2.0-or-later
// Settings' sidebar: the search field over a scrolling list of categories,
// each with its icon.
//
// The compositor draws the icons from artwork it carries (app_icon.v), so one
// that is older than the icons gets the list it knows: text alone
// (app_extended_settings_icons).
module main

import math
import ui2

// The icons, by category: the order of SettingsCategory. tools/genicons.v
// draws them.
const settings_category_icons = ['asset:settings_appearance', 'asset:settings_date_time',
	'asset:settings_language', 'asset:settings_theme', 'asset:settings_wallpaper',
	'asset:settings_wifi', 'asset:settings_display', 'asset:settings_battery', 'asset:settings_power',
	'asset:settings_keyboard', 'asset:settings_about', 'asset:settings_sound',
	'asset:settings_bluetooth', 'asset:settings_printers', 'asset:settings_users',
	'asset:settings_network', 'asset:settings_privacy', 'asset:settings_storage',
	'asset:settings_updates', 'asset:settings_accessibility', 'asset:settings_clock',
	'asset:settings_session', 'asset:settings_shortcuts', 'asset:settings_gestures',
	'asset:settings_taskbar', 'asset:settings_pointer', 'asset:settings_graphics']!

// Their artwork is a multiple of this size, so they are sharp at 1x and 2x.
const settings_icon_size = 20
// The sidebar without icons, and with them: wide enough for the longest
// category in every language. In a smaller window it gives way first, so that
// the pane beside it keeps its width, as far as room for most names.
const settings_sidebar_width = 132
const settings_icon_sidebar_width = 208
const settings_icon_sidebar_narrow = 152
const settings_pane_width = 487
const settings_sidebar_inset = 8
const settings_category_label_x = 36
const settings_category_top = 56
const settings_category_height = 28
const settings_category_pitch = settings_category_height + 1
const settings_category_scrollbar_width = 8

fn (c SettingsCategory) icon() string {
	return settings_category_icons[int(c)]
}

// settings_icons_offered says whether the compositor showing this window has
// the categories' artwork.
fn settings_icons_offered() bool {
	return app_compositor_extended & app_extended_settings_icons != 0
}

// settings_sidebar_span is how wide the sidebar is in a window this wide.
fn settings_sidebar_span(width int) int {
	if !settings_icons_offered() {
		return settings_sidebar_width
	}
	return math.max(settings_icon_sidebar_narrow, math.min(settings_icon_sidebar_width,
		width - 1 - settings_pane_width))
}

// settings_category_label_width is the room for a category's name beside its
// icon, in a list this wide.
fn settings_category_label_width(row_width int) int {
	return row_width - 2 * settings_sidebar_inset - settings_category_label_x - 4
}

fn settings_category_visible_rows(height int) int {
	return math.min(settings_sidebar_categories.len, math.max(0, (height - settings_category_top + 1) / settings_category_pitch))
}

fn (mut a SettingsApp) category_rows(span int, height int) []ui2.Element {
	visible := settings_category_visible_rows(height)
	total := settings_sidebar_categories.len
	mut rows := frame_elements(visible + 2)
	rows << a.search_field(span)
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
		span - settings_category_scrollbar_width
	} else {
		span
	}
	for row in 0 .. visible {
		category := settings_sidebar_categories[a.category_offset + row]
		rows << a.category_row(category, settings_category_top + row * settings_category_pitch,
			row_width)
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

// A category's row: its icon and its name, on a rounded highlight while it is
// the one shown.
fn (a &SettingsApp) category_row(category SettingsCategory, y int, row_width int) ui2.Element {
	selected := category == a.category
	title := category.title()
	action := settings_category_actions[settings_categories.index(category)]
	style := ui2.TextStyle{
		color: if selected { body_heading } else { body_text }
		size:  13
		bold:  selected
	}
	if !settings_icons_offered() {
		return ui2.clickable_view(action, ui2.rect(0, f64(y), f64(row_width), settings_category_height),
			ui2.BoxStyle{
			bg:          settings_category_selected
			transparent: !selected
		}, frame_child(ui2.label('', title, ui2.rect(18, 0, f64(row_width - 24), settings_category_height),
			style)))
	}
	mut contents := frame_elements(2)
	contents << ui2.image('', category.icon(), ui2.rect(settings_sidebar_inset, (settings_category_height - settings_icon_size) / 2,
		settings_icon_size, settings_icon_size))
	contents << ui2.label('', title, ui2.rect(settings_category_label_x, 0, f64(settings_category_label_width(row_width)),
		settings_category_height), style)
	return ui2.Element{
		...ui2.button(action, '', ui2.rect(settings_sidebar_inset, f64(y), f64(row_width - 2 * settings_sidebar_inset),
			settings_category_height), ui2.BoxStyle{
			bg:          settings_category_selected
			transparent: !selected
			radius:      6
		}, ui2.TextStyle{})
		children:            contents
		// The tint under the pointer.
		native_style:        !selected
		accessibility_label: title
		accessibility_value: if selected { tr('settings.choice.selected') } else { '' }
	}
}

fn (a &SettingsApp) pointer_input_enabled() bool {
	return true
}

fn (a &SettingsApp) pointer_moves_matter() bool {
	return a.category_scroll_grab >= 0
}

fn (mut a SettingsApp) pointer_event(phase AppPointerPhase, button AppPointerButton, scroll int,
	x int, y int, width int, height int) {
	if button == .left {
		a.category_scroll_grab = -1
	}
	visible := settings_category_visible_rows(height)
	maximum := settings_sidebar_categories.len - visible
	if visible == 0 || maximum == 0 {
		return
	}
	span := settings_sidebar_span(width)
	local_y := y - settings_category_top
	in_sidebar := x >= 0 && x < span && local_y >= 0 && y < height
	if phase == .scroll && in_sidebar {
		step := math.min(3, visible)
		a.category_offset = int(math.min(i64(maximum), math.max(i64(0), i64(a.category_offset) - i64(scroll) * step)))
		return
	}
	track := visible * settings_category_pitch - 1
	pressing_track := phase == .down && button == .left && in_sidebar
		&& x >= span - settings_category_scrollbar_width && local_y < track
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
