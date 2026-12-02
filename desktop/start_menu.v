// Copyright (c) 2026 Alexander Medvednikov. All rights reserved.
// Use of this source code is governed by a GPL v2 license
// that can be found in the LICENSE file.

// SPDX-License-Identifier: GPL-2.0-or-later
// The Start menu. Its two-column layout follows Windows 7: frequently used
// programs on a light pane, system destinations on the tinted pane, an All
// Programs view, search at the bottom and a session button in the lower right.
module main

import ui2

const action_start_toggle = 'start.toggle'
const action_start_panel = 'start.panel'
const action_start_all = 'start.all'
const action_start_back = 'start.back'
const action_start_previous = 'start.previous'
const action_start_next = 'start.next'
const action_start_search = 'start.search'
const action_start_files = 'start.files'
const action_start_settings = 'start.settings'
const action_start_terminal = 'start.terminal'
const action_start_activity = 'start.activity'
const action_start_system = 'start.system'
const action_start_welcome = 'start.welcome'
const action_start_shutdown = 'start.shutdown'
const action_start_restart = 'start.restart'
const action_start_sleep = 'start.sleep'
const action_start_launch_prefix = 'start.launch.'
const action_start_documents = 'start.documents'
const action_start_recent = 'start.recent'
const action_start_recent_back = 'start.recent.back'
const action_start_recent_prefix = 'start.recent.'
const action_start_jump_prefix = 'start.jump.'
const app_start_jump_actions = ['start.jump.0', 'start.jump.1', 'start.jump.2', 'start.jump.3',
	'start.jump.4', 'start.jump.5', 'start.jump.6', 'start.jump.7', 'start.jump.8', 'start.jump.9',
	'start.jump.10', 'start.jump.11', 'start.jump.12', 'start.jump.13', 'start.jump.14',
	'start.jump.15', 'start.jump.16', 'start.jump.17', 'start.jump.18', 'start.jump.19',
	'start.jump.20', 'start.jump.21', 'start.jump.22', 'start.jump.23', 'start.jump.24',
	'start.jump.25', 'start.jump.26', 'start.jump.27', 'start.jump.28', 'start.jump.29', 'start.jump.30',
	'start.jump.31', 'start.jump.32', 'start.jump.33',
	'start.jump.34', 'start.jump.35', 'start.jump.36',
	'start.jump.37', 'start.jump.38', 'start.jump.39', 'start.jump.40', 'start.jump.41', 'start.jump.42', 'start.jump.43', 'start.jump.44', 'start.jump.45', 'start.jump.46', 'start.jump.47', 'start.jump.48',
	'start.jump.49', 'start.jump.50', 'start.jump.51', 'start.jump.52']
const start_recent_item_actions = ['start.recent.0', 'start.recent.1', 'start.recent.2',
	'start.recent.3', 'start.recent.4', 'start.recent.5', 'start.recent.6', 'start.recent.7',
	'start.recent.8', 'start.recent.9', 'start.recent.10', 'start.recent.11']
// The Recent Items pane lists every program's history rather than one's.
const start_recent_all = -2
const start_recent_none = -1

const start_button_width = 42
const start_menu_preferred_width = 460
const start_menu_preferred_height = 548
const start_menu_margin = 8
const start_menu_left_width = 280
const start_menu_row_height = 34
const start_menu_search_height = 32
const start_menu_page_height = 30
const start_menu_page_gap = 6
const start_menu_max_query = 48
// From one session button to the one above it.
const start_menu_power_pitch = 38

// A new profile has no history yet. Windows 7 seeded its recent-programs list
// the same way; the first launches replace these.
const start_menu_favorites = [0, 3, 1, 2, 6, 7, 8, 9, 10, 11]

// This blue-grey shell remains recognizable against every wallpaper and both
// chrome themes. The light program pane supplies the high-density reading
// surface used by the original menu.
const start_menu_shell = u32(0x294a73)
const start_menu_left = u32(0xf7f9fc)
const start_menu_item_hover = u32(0xdceafb)
const start_menu_text = u32(0x243044)
const start_menu_muted = u32(0x738096)
const start_menu_right_text = u32(0xf5f8fc)
const start_menu_right_hover = u32(0x41658f)
const start_menu_separator = u32(0xd7dce5)
const start_menu_search_bg = u32(0xffffff)
const start_menu_power = u32(0x3d6592)
const start_menu_power_hover = u32(0x527ba9)

// Windows XP supplies its own layout and destinations in start_menu_luna.v.
fn (d &Desktop) start_menu_luna() bool {
	return !d.mobile_layout() && d.theme().chrome == .luna
}

fn (d &Desktop) start_menu_rect() ui2.Rect {
	if d.mobile_layout() {
		return d.mobile_start_menu_rect()
	}
	luna := d.start_menu_luna()
	mut width := if luna { luna_menu_width } else { start_menu_preferred_width }
	if width > d.canvas.width - 2 * start_menu_margin {
		width = d.canvas.width - 2 * start_menu_margin
	}
	mut height := if luna { luna_menu_height } else { start_menu_preferred_height }
	available_height := d.canvas.height - d.taskbar_height() - start_menu_margin
	if height > available_height {
		height = available_height
	}
	if width < 1 {
		width = 1
	}
	if height < 1 {
		height = 1
	}
	mut x := if d.taskbar_theme().dock {
		(d.canvas.width - width) / 2
	} else {
		d.taskbar_padding()
	}
	if x + width > d.canvas.width - start_menu_margin {
		x = d.canvas.width - start_menu_margin - width
	}
	if x < start_menu_margin {
		x = start_menu_margin
	}
	if luna {
		// Windows XP's menu rises from the Start button, in the screen's corner.
		x = 0
	}
	return ui2.rect(f64(x), f64(d.canvas.height - d.taskbar_height() - height), f64(width), f64(height))
}

// start_menu_pane_height is the height of the program pane: the menu less
// its margins, or under Windows XP less its top border and footer.
fn (d &Desktop) start_menu_pane_height() int {
	height := int(d.start_menu_rect().height)
	if d.mobile_layout() {
		return height - mobile_start_footer
	}
	return if d.start_menu_luna() { luna_menu_pane_height(height) } else { height - 14 }
}

// start_menu_search_y is where the search field starts in a pane of this
// height. Windows XP's menu has no such field, so there it only takes its
// place, at the bottom, once something has been typed or Search has been
// chosen from the places.
fn (d &Desktop) start_menu_search_y(pane_height int) int {
	if d.start_menu_luna() && d.start_menu_query.len == 0 && !d.start_menu_searching {
		return pane_height
	}
	return pane_height - start_menu_search_height - 8
}

fn (mut d Desktop) toggle_start_menu() {
	if d.start_menu_open {
		d.close_start_menu()
		return
	}
	d.close_taskbar_preview()
	d.close_tray_flyout()
	d.refresh_package_apps()
	d.start_menu_open = true
	d.start_menu_all_apps = d.mobile_layout()
	d.start_menu_page = 0
	d.start_menu_searching = false
	d.start_menu_power_open = false
	d.set_start_menu_recent(start_recent_none)
	d.free_start_menu_query()
	d.start_menu_query = []u8{cap: start_menu_max_query}
	// Search only appends and removes bytes; no slices escape from this buffer.
	// Marking that fact lets V release an old allocation if this ever grows.
	unsafe { d.start_menu_query.flags |= .noslices }
	d.dirty = true
}

fn (mut d Desktop) close_start_menu() {
	if !d.start_menu_open {
		return
	}
	d.start_menu_open = false
	d.start_menu_all_apps = false
	d.start_menu_page = 0
	d.start_menu_searching = false
	d.start_menu_power_open = false
	d.set_start_menu_recent(start_recent_none)
	d.free_start_menu_query()
	d.set_hover('')
	d.dirty = true
}

fn (mut d Desktop) free_start_menu_query() {
	if d.start_menu_query.cap > 0 {
		unsafe { d.start_menu_query.free() }
		d.start_menu_query = []u8{}
	}
}

fn (d &Desktop) start_menu_query_text() string {
	if d.start_menu_query.len == 0 {
		return ''
	}
	return unsafe { tos(d.start_menu_query.data, d.start_menu_query.len) }
}

fn (mut d Desktop) start_menu_element() ui2.Element {
	if d.mobile_layout() {
		return d.mobile_start_menu_element()
	}
	if d.start_menu_luna() {
		return d.luna_start_menu_element()
	}
	frame := d.start_menu_rect()
	width := int(frame.width)
	height := int(frame.height)
	left_x := 7
	left_y := 7
	mut left_width := start_menu_left_width
	if left_width > width - 142 {
		left_width = width * 3 / 5
	}
	left_height := height - 14
	right_x := left_x + left_width + 9
	right_width := width - right_x - 8

	mut children := frame_elements(12)
	children << d.start_menu_program_pane(left_x, left_y, left_width, left_height)

	// The user tile occupies the place Windows 7 reserved above its system
	// links. The same standalone V is used on the Start button itself.
	badge_size := 48
	// Append the constructor directly. frame_child's value parameter makes
	// V3 clone image_path, which this borrowed compositor tree never owns.
	mut badge_children := frame_elements(1)
	badge_children << ui2.button_with_image('', '', 'builtin:vinix', ui2.rect(0, 0, f64(badge_size), f64(badge_size)), ui2.BoxStyle{
		transparent: true
	}, ui2.TextStyle{
		color: 0xffffff
	})
	children << ui2.view('start.user.badge', ui2.rect(f64(right_x + 8), 12, f64(badge_size), f64(badge_size)), ui2.BoxStyle{
		bg: d.theme().accent
		radius: 8
	}, badge_children)
	children << ui2.label('start.user.name', 'Vinix', ui2.rect(f64(right_x + 64), 22, f64(right_width - 66), 28), ui2.TextStyle{
		color: start_menu_right_text
		size: 15
		bold: true
	})
	if desktop_managed_session {
		children << d.start_menu_power_button(action_start_power, 'Account…', right_x, 17, right_width)
	}

	if d.start_menu_recent_app != start_recent_none {
		d.start_menu_recent_pane(mut children, right_x, 76, right_width, height - 62 - 76 - d.start_menu_power_rise())
	} else {
		mut right_y := 76
		children << d.start_menu_right_button(action_start_files, tr('app.files'), 'builtin:toolbar_folder', right_x, right_y, right_width)
		right_y += 37
		children << d.start_menu_right_button(action_start_documents, tr('start.documents'), 'builtin:toolbar_document', right_x, right_y, right_width)
		right_y += 37
		children << d.start_menu_right_button(action_start_recent, tr('start.recent_items'), 'builtin:toolbar_clock', right_x, right_y, right_width)
		right_y += 45
		children << ui2.view('start.right.rule', ui2.rect(f64(right_x + 8), f64(right_y - 5), f64(right_width - 16), 1), ui2.BoxStyle{
			bg: 0x6c86a5
		}, [])
		children << d.start_menu_right_button(action_start_settings, tr('app.settings'), 'builtin:toolbar_gear', right_x, right_y, right_width)
		right_y += 37
		children << d.start_menu_right_button(action_start_system, tr('window.system'), 'builtin:toolbar_monitor', right_x, right_y, right_width)
		right_y += 45
		children << ui2.view('start.right.rule2', ui2.rect(f64(right_x + 8), f64(right_y - 5), f64(right_width - 16), 1), ui2.BoxStyle{
			bg: 0x6c86a5
		}, [])
		children << d.start_menu_right_button(action_start_terminal, tr('app.terminal'), 'builtin:toolbar_terminal', right_x, right_y, right_width)
		right_y += 37
		children << d.start_menu_right_button(action_start_activity, tr('app.activity_monitor'), 'builtin:toolbar_activity', right_x, right_y, right_width)
		right_y += 37
		children << d.start_menu_right_button(action_start_welcome, tr('start.help'), 'builtin:toolbar_help', right_x, right_y, right_width)
	}

	// The session buttons stack upward from the corner: Shut down where it has
	// always been, Restart above it, and above that Sleep, on a machine whose
	// kernel can.
	power_width := if right_width > 138 { 128 } else { right_width - 8 }
	power_x := right_x + right_width - power_width
	mut power_y := height - 49
	children << d.start_menu_power_button(action_start_shutdown, tr('start.shut_down'), power_x, power_y, power_width)
	power_y -= start_menu_power_pitch
	children << d.start_menu_power_button(action_start_restart, tr('start.restart'), power_x, power_y, power_width)
	if d.idle.sleep_available {
		power_y -= start_menu_power_pitch
		children << d.start_menu_power_button(action_start_sleep, tr('start.sleep'), power_x, power_y, power_width)
	}
	if desktop_managed_session && d.start_menu_power_open {
		d.luna_menu_power_choices(mut children, width, height - 49)
	}

	// Clickable rather than a plain view so empty space in the menu consumes a
	// click instead of activating the window visible underneath it.
	return ui2.clickable_view(action_start_panel, frame, ui2.BoxStyle{
		bg: start_menu_shell
		radius: 8
	}, children)
}

// One of the session buttons in the lower right corner: its line glyph and
// name on a quiet tile that lightens under the pointer.
fn (d &Desktop) start_menu_power_button(action string, title string, x int, y int, width int) ui2.Element {
	icon := match action {
		action_start_shutdown { 'builtin:toolbar_power' }
		action_start_restart { 'builtin:toolbar_restart' }
		action_start_sleep { 'builtin:toolbar_moon' }
		else { '' }
	}
	height := if d.mobile_layout() { 44 } else { 34 }
	return ui2.button_with_image(action, title, icon, ui2.rect(f64(x), f64(y), f64(width), f64(height)),
		ui2.BoxStyle{
		bg:     if d.hover == action { start_menu_power_hover } else { start_menu_power }
		radius: 6
	}, ui2.TextStyle{
		color: start_menu_right_text
		size:  12
		align: .left
	})
}

// start_menu_plain_back is the Back label without the arrow the translations
// put before it, which the Start menu draws as a glyph. It borrows the text.
fn start_menu_plain_back(text string) string {
	mut start := 0
	for start < text.len && (text[start] == `<` || text[start] == ` `) {
		start++
	}
	return if start < text.len { unsafe { tos(&text.str[start], text.len - start) } } else { text }
}

// How far the session buttons above Shut down reach into the column over
// them, which the list of recent items gives up.
fn (d &Desktop) start_menu_power_rise() int {
	return if d.idle.sleep_available { 2 * start_menu_power_pitch } else { start_menu_power_pitch }
}

fn (mut d Desktop) start_menu_program_pane(x int, y int, width int, height int) ui2.Element {
	luna := d.start_menu_luna()
	// A Windows XP row is three elements: the row, its icon and its label.
	mut children := frame_elements(if luna { 64 } else { 24 })
	search_y := d.start_menu_search_y(height)
	if d.start_menu_query.len > 0 {
		d.start_menu_filtered_programs(mut children, 8, search_y - 5, width)
	} else if d.start_menu_all_apps {
		back_lit := d.hover == action_start_back
		children << ui2.button_with_image(action_start_back, if luna {
			tr('start.back')
		} else {
			start_menu_plain_back(tr('start.back'))
		}, if luna { '' } else { 'builtin:toolbar_back' }, ui2.rect(7, 7, f64(width - 14), 30), ui2.BoxStyle{
			bg: if back_lit { d.start_menu_hover_color() } else { d.start_menu_pane_color() }
			radius: if luna { 2 } else { 4 }
		}, ui2.TextStyle{
			color: if luna && back_lit { luna_menu_select_text } else { start_menu_text }
			size: 12
			bold: true
			align: .left
		})
		d.start_menu_all_programs(mut children, 40, search_y - 5, width)
	} else {
		// Pinned programs first, then the recently used ones below a rule, as
		// Windows 7 arranged its left column.
		mut row_y := if luna { 4 } else { 9 }
		row_height := if luna { luna_menu_program_height } else { 38 }
		limit := search_y - 39
		for index in d.start_pins {
			if index < 0 || index >= available_apps.len || row_y + row_height > limit {
				continue
			}
			// Windows XP sets what is pinned in bold.
			d.start_menu_app_row(mut children, index, 7, row_y, width - 14, row_height, luna)
			row_y += row_height
		}
		if d.start_pins.len > 0 && row_y + 8 < limit {
			children << ui2.view('start.pins.rule', ui2.rect(f64(if luna { 32 } else { 12 }), f64(row_y + 3), f64(width - if luna { 64 } else { 24 }), 1), ui2.BoxStyle{
				bg: start_menu_separator
			}, [])
			row_y += 8
		}
		recent := if d.recent_programs.len > 0 { d.recent_programs } else if luna { luna_menu_favorites } else { start_menu_favorites }
		for index in recent {
			if index < 0 || index >= available_apps.len || d.start_is_pinned(index) {
				continue
			}
			if row_y + row_height > limit {
				break
			}
			d.start_menu_app_row(mut children, index, 7, row_y, width - 14, row_height, false)
			row_y += row_height
		}
		all_y := search_y - 39
		children << ui2.view('start.programs.rule', ui2.rect(f64(if luna { 32 } else { 12 }), f64(all_y - 2), f64(width - if luna { 64 } else { 24 }), 1), ui2.BoxStyle{
			bg: start_menu_separator
		}, [])
		if luna {
			d.luna_menu_all_programs(mut children, 7, all_y + 2, width - 14, 33)
		} else {
			// The arrow is a glyph before the name, as in Windows 7, rather
			// than the > the translations end with.
			children << ui2.button_with_image(action_start_all, luna_menu_plain(tr('start.all_programs')),
				'builtin:toolbar_forward', ui2.rect(7, f64(all_y + 2), f64(width - 14), 33), ui2.BoxStyle{
				bg:     if d.hover == action_start_all { start_menu_item_hover } else { start_menu_left }
				radius: 4
			}, ui2.TextStyle{
				color: start_menu_text
				size:  12
				bold:  true
				align: .left
			})
		}
	}

	if search_y < height {
		search_text := if d.start_menu_query.len > 0 {
			d.start_menu_query_text()
		} else {
			tr('start.search')
		}
		children << ui2.button_with_image(action_start_search, search_text, 'builtin:search', ui2.rect(7, f64(search_y), f64(width - 14), f64(start_menu_search_height)), ui2.BoxStyle{
			bg: if luna {
				luna_menu_search
			} else if d.start_menu_searching {
				u32(0xffffff)
			} else {
				start_menu_search_bg
			}
			radius: if luna { 2 } else { 4 }
		}, ui2.TextStyle{
			color: if d.start_menu_query.len > 0 { start_menu_text } else { start_menu_muted }
			size: 11
			align: .left
		})
	}

	return ui2.view('start.programs', ui2.rect(f64(x), f64(y), f64(width), f64(height)), ui2.BoxStyle{
		bg: d.start_menu_pane_color()
		radius: if luna { 0 } else { 6 }
	}, children)
}

// The program pane's sheet, and a row of it under the pointer: the desktop's
// own pale colours, or Windows XP's white and its selection's blue.
fn (d &Desktop) start_menu_pane_color() u32 {
	return if d.start_menu_luna() { luna_menu_pane } else { start_menu_left }
}

fn (d &Desktop) start_menu_hover_color() u32 {
	return if d.start_menu_luna() { luna_menu_select } else { start_menu_item_hover }
}

// A page keeps program rows readable instead of dividing the remaining height
// by the size of the catalog. Very small screens omit rows that cannot fit.
struct StartMenuPage {
	capacity    int
	page        int
	pages       int
	first       int
	end         int
	rows_bottom int
	controls_y  int
	row_height  int
	controls_height int
}

fn start_menu_page_layout(top int, bottom int, count int, requested int, mobile bool) StartMenuPage {
	row_height := if mobile { 44 } else { start_menu_row_height }
	controls_height := if mobile { 44 } else { start_menu_page_height }
	available := if bottom > top { bottom - top } else { 0 }
	mut capacity := available / row_height
	paged := count > capacity
	mut rows_bottom := bottom
	if paged {
		rows_bottom -= controls_height + start_menu_page_gap
		capacity = if rows_bottom > top { (rows_bottom - top) / row_height } else { 0 }
	}
	if capacity < 1 { capacity = 1 }
	pages := if count > 0 { (count - 1) / capacity + 1 } else { 1 }
	page := if requested < 0 { 0 } else if requested >= pages { pages - 1 } else { requested }
	first := page * capacity
	end := if first + capacity < count { first + capacity } else { count }
	return StartMenuPage{ capacity: capacity, page: page, pages: pages, first: first, end: end,
		rows_bottom: rows_bottom, controls_y: bottom - controls_height, row_height: row_height,
		controls_height: controls_height }
}

fn (d &Desktop) start_menu_result_count() int {
	if d.start_menu_query.len == 0 { return desktop_menu_count() }
	mut count := 0
	for index in 0 .. desktop_menu_count() {
		if desktop_menu_matches(index, d.start_menu_query_text()) { count++ }
	}
	return count
}

fn (d &Desktop) start_menu_current_page() StartMenuPage {
	height := d.start_menu_pane_height()
	top := if d.start_menu_query.len == 0 && d.start_menu_all_apps { 40 } else { 8 }
	bottom := d.start_menu_search_y(height) - 5
	return start_menu_page_layout(top, bottom, d.start_menu_result_count(), d.start_menu_page,
		d.mobile_layout())
}

fn (mut d Desktop) change_start_menu_page(delta int) {
	if d.start_menu_query.len == 0 && !d.start_menu_all_apps { return }
	page := d.start_menu_current_page()
	mut next := page.page
	if delta > 0 && next < page.pages - 1 { next++ }
	if delta < 0 && next > 0 { next-- }
	d.start_menu_page = next
	d.set_start_menu_recent(start_recent_none)
	d.dirty = true
}

fn (d &Desktop) start_menu_page_controls(mut children []ui2.Element, page StartMenuPage,
	top int, width int) {
	if page.pages <= 1 || page.controls_y < top { return }
	button_width := (width - 20) / 2
	if button_width < 1 { return }
	for slot in 0 .. 2 {
		id := if slot == 0 { action_start_previous } else { action_start_next }
		title := if slot == 0 { tr('start.previous_page') } else { tr('start.next_page') }
		enabled := if slot == 0 { page.page > 0 } else { page.page < page.pages - 1 }
		lit := enabled && d.hover == id
		children << ui2.button(id, title, ui2.rect(f64(7 + slot * (button_width + 6)),
			f64(page.controls_y), f64(button_width), f64(page.controls_height)), ui2.BoxStyle{
			bg: if lit { d.start_menu_hover_color() } else { d.start_menu_pane_color() }
			radius: if d.start_menu_luna() { 2 } else { 4 }
		}, ui2.TextStyle{ color: if !enabled {
				start_menu_muted
			} else if lit && d.start_menu_luna() {
				luna_menu_select_text
			} else {
				start_menu_text
			},
			size: 12, align: .center })
	}
}

fn (mut d Desktop) start_menu_all_programs(mut children []ui2.Element, top int, bottom int, width int) {
	page := start_menu_page_layout(top, bottom, desktop_menu_count(), d.start_menu_page,
		d.mobile_layout())
	d.start_menu_page = page.page
	mut row_y := top
	for index in page.first .. page.end {
		if row_y + page.row_height > page.rows_bottom { break }
		d.start_menu_program_row(mut children, index, 7, row_y, width - 14, page.row_height,
			false)
		row_y += page.row_height
	}
	d.start_menu_page_controls(mut children, page, top, width)
}

fn (mut d Desktop) start_menu_filtered_programs(mut children []ui2.Element, top int, bottom int,
	width int) {
	count := d.start_menu_result_count()
	page := start_menu_page_layout(top, bottom, count, d.start_menu_page, d.mobile_layout())
	d.start_menu_page = page.page
	if count == 0 {
		if bottom - top >= 36 {
			children << ui2.label('start.no_results', tr('start.no_results'), ui2.rect(18, f64(top + 12), f64(width - 36), 24), ui2.TextStyle{
				color: start_menu_muted
				size: 12
			})
		}
		return
	}
	mut slot := 0
	mut row_y := top
	for index in 0 .. desktop_menu_count() {
		if !desktop_menu_matches(index, d.start_menu_query_text()) { continue }
		if slot >= page.end || row_y + page.row_height > page.rows_bottom { break }
		if slot >= page.first {
			d.start_menu_program_row(mut children, index, 7, row_y, width - 14, page.row_height,
				false)
			row_y += page.row_height
		}
		slot++
	}
	d.start_menu_page_controls(mut children, page, top, width)
}

fn (d &Desktop) start_menu_app_button(index int, x int, y int, width int, height int) ui2.Element {
	if index >= available_apps.len { return d.package_menu_button(index, x, y, width, height) }
	factory := &available_apps[index]
	id := app_start_actions[index]
	return ui2.button_with_image(id, app_title_text(factory.title), factory.icon, ui2.rect(f64(x), f64(y), f64(width), f64(height)), ui2.BoxStyle{
		bg: if d.hover == id { start_menu_item_hover } else { start_menu_left }
		radius: 4
	}, ui2.TextStyle{
		color: start_menu_text
		size: 12
		align: .left
	})
}

// start_menu_program_row appends a program's row: one button carrying its
// icon and its name, or Windows XP's row with the icon at its full size.
fn (d &Desktop) start_menu_program_row(mut children []ui2.Element, index int, x int, y int, width int,
	height int, bold bool) {
	if !d.start_menu_luna() {
		children << d.start_menu_app_button(index, x, y, width, height)
		return
	}
	if index >= available_apps.len {
		app := &packaged_apps.apps[index - available_apps.len]
		d.luna_menu_row(mut children, app.start_action, app.name, 'builtin:window', x, y, width,
			height, luna_menu_program_icon, bold, luna_menu_program_text)
		return
	}
	factory := &available_apps[index]
	if index == 1 && height == luna_menu_program_height {
		d.luna_menu_row(mut children, app_start_actions[index], tr('start.xp.internet'), factory.icon,
			x, y, width, height, luna_menu_program_icon, true, luna_menu_program_text)
		children << ui2.label('', 'Mozilla Firefox', ui2.rect(f64(x + luna_menu_program_icon + 8),
			f64(y + 21), f64(width - luna_menu_program_icon - 12), 18), ui2.TextStyle{
			color: if d.hover == app_start_actions[index] { luna_menu_select_text } else { 0x808080 }
			size: 12, lines: 1
		})
		return
	}
	d.luna_menu_row(mut children, app_start_actions[index], app_title_text(factory.title), factory.icon,
		x, y, width, height, luna_menu_program_icon, bold, luna_menu_program_text)
}

// start_menu_app_row is a program's row with, for a program that keeps a
// history, the arrow that shows its recent items in the right column.
fn (d &Desktop) start_menu_app_row(mut children []ui2.Element, index int, x int, y int, width int,
	height int, bold bool) {
	d.start_menu_program_row(mut children, index, x, y, width, height, bold)
	if index >= app_start_jump_actions.len || !jump_list_has_recent(available_apps[index].process_name) {
		return
	}
	id := app_start_jump_actions[index]
	open := d.start_menu_recent_app == index
	luna := d.start_menu_luna()
	// On a row lit in Windows XP's blue the arrow is white, as its label is.
	row_lit := luna && (d.hover == app_start_actions[index] || d.hover == id || open)
	children << ui2.button_with_image(id, '', 'builtin:arrow_right', ui2.rect(f64(x + width - 30),
		f64(y + 4), 26, f64(height - 8)), ui2.BoxStyle{
		bg:          d.start_menu_hover_color()
		radius:      if luna { 2 } else { 4 }
		transparent: !open && d.hover != id
	}, ui2.TextStyle{
		color: if row_lit { luna_menu_select_text } else { start_menu_muted }
	})
}

// start_menu_recent_pane replaces the system links with a program's recent
// items, or with every program's for Recent Items.
fn (d &Desktop) start_menu_recent_pane(mut children []ui2.Element, x int, y int, width int,
	height int) {
	title := if d.start_menu_recent_app >= 0 && d.start_menu_recent_app < available_apps.len {
		app_title_text(available_apps[d.start_menu_recent_app].title)
	} else {
		tr('start.recent_items')
	}
	children << ui2.button_with_image(action_start_recent_back, title, 'builtin:arrow_left', ui2.rect(f64(x),
		f64(y), f64(width), 30), ui2.BoxStyle{
		bg:     if d.hover == action_start_recent_back { start_menu_right_hover } else { start_menu_shell }
		radius: 4
	}, ui2.TextStyle{
		color: start_menu_right_text
		size:  12
		bold:  true
		align: .left
	})
	children << ui2.view('start.recent.rule', ui2.rect(f64(x + 8), f64(y + 35), f64(width - 16), 1), ui2.BoxStyle{
		bg: 0x6c86a5
	}, [])
	if d.start_menu_recent_items.len == 0 {
		children << ui2.label('start.recent.empty', tr('start.recent_empty'), ui2.rect(f64(x + 10),
			f64(y + 44), f64(width - 20), 22), ui2.TextStyle{
			color: 0xb9c7d9
			size:  12
		})
		return
	}
	mut row_y := y + 42
	for slot in 0 .. d.start_menu_recent_items.len {
		if slot >= start_recent_item_actions.len || slot >= d.start_menu_recent_titles.len
			|| row_y + 32 > y + height {
			break
		}
		children << d.start_menu_right_button(start_recent_item_actions[slot], d.start_menu_recent_titles[slot],
			if d.start_menu_recent_dirs[slot] { 'builtin:folder' } else { 'builtin:file' }, x,
			row_y, width)
		row_y += 34
	}
}

// set_start_menu_recent reads the history once when the pane opens, rather
// than from disk on every redraw.
fn (mut d Desktop) set_start_menu_recent(app int) {
	if app == d.start_menu_recent_app {
		return
	}
	free_recent_items(d.start_menu_recent_items)
	unsafe {
		// []string.free releases every title as well as the array.
		d.start_menu_recent_titles.free()
		d.start_menu_recent_dirs.free()
	}
	d.start_menu_recent_items = []RecentItem{}
	d.start_menu_recent_titles = []string{}
	d.start_menu_recent_dirs = []bool{}
	d.start_menu_recent_app = app
	d.dirty = true
	if app == start_recent_none {
		return
	}
	name := if app >= 0 && app < available_apps.len { available_apps[app].process_name } else { '' }
	d.start_menu_recent_items = recent_items_for(d.home, name, start_recent_item_actions.len)
	for item in d.start_menu_recent_items {
		d.start_menu_recent_titles << recent_item_title(item.path)
		d.start_menu_recent_dirs << if info := desktop_stat(item.path) { info.is_dir } else { false }
	}
}

// Resting on a program's arrow shows its recent items; moving to another
// program puts the system links back, as the Windows 7 menu did.
fn (mut d Desktop) update_start_menu_hover() {
	if !d.start_menu_open {
		return
	}
	if d.hover.starts_with(action_start_jump_prefix) {
		d.set_start_menu_recent(d.hover[action_start_jump_prefix.len..].int())
		return
	}
	if d.start_menu_recent_app >= 0 && d.hover.starts_with(action_start_launch_prefix) {
		index := d.hover[action_start_launch_prefix.len..].int()
		if index != d.start_menu_recent_app {
			d.set_start_menu_recent(start_recent_none)
		}
	}
}

fn (d &Desktop) start_context_entries(index int) []ui2.MenuEntry {
	mut entries := []ui2.MenuEntry{cap: 4}
	entries << ui2.MenuEntry{
		id:    start_context_open
		title: tr('start.context.open')
	}
	entries << if d.start_is_pinned(index) {
		ui2.MenuEntry{
			id:    start_context_unpin_start
			title: tr('start.context.unpin_start')
		}
	} else {
		ui2.MenuEntry{
			id:    start_context_pin_start
			title: tr('start.context.pin_start')
		}
	}
	entries << if d.taskbar_is_pinned(index) {
		ui2.MenuEntry{
			id:    start_context_unpin_taskbar
			title: tr('start.context.unpin_taskbar')
		}
	} else {
		ui2.MenuEntry{
			id:    start_context_pin_taskbar
			title: tr('start.context.pin_taskbar')
		}
	}
	if shortcut_order_contains(d.recent_programs, index) && !d.start_is_pinned(index) {
		entries << ui2.MenuEntry{
			id:    start_context_forget
			title: tr('start.context.forget')
		}
	}
	return entries
}

fn (mut d Desktop) start_context_action(action string, index int) {
	if index < 0 || index >= available_apps.len {
		return
	}
	match action {
		start_context_open {
			d.close_start_menu()
			d.launch_index(index)
		}
		start_context_pin_start {
			d.pin_start_app_in(d.home, index)
		}
		start_context_unpin_start {
			d.unpin_start_app_in(d.home, index)
		}
		start_context_pin_taskbar {
			d.pin_taskbar_app_in(d.home, index)
		}
		start_context_unpin_taskbar {
			d.unpin_taskbar_app_in(d.home, index)
		}
		start_context_forget {
			d.forget_recent_program_in(d.home, index)
		}
		else {}
	}
	d.dirty = true
}

fn (d &Desktop) start_menu_right_button(id string, title string, icon string, x int, y int,
	width int) ui2.Element {
	return ui2.button_with_image(id, title, icon, ui2.rect(f64(x), f64(y), f64(width), 35), ui2.BoxStyle{
		bg: if d.hover == id { start_menu_right_hover } else { start_menu_shell }
		radius: 4
	}, ui2.TextStyle{
		color: start_menu_right_text
		size: 12
		align: .left
	})
}

// Windows' Start search is ASCII here because the desktop's baked font is
// ASCII. Comparing folded bytes avoids allocating lowercase copies every time
// the element tree is rebuilt.
// app_matches finds a program by what it is called in either the desktop's
// language or English, so a Russian user can type «каль» or «calc».
fn app_matches(title string, query string) bool {
	return start_menu_matches(title, query) || start_menu_matches(app_title_text(title), query)
}

// start_menu_matches is a substring search that ignores case and accents,
// rune by rune and without allocating: «ТЕРМ» finds Терминал, and
// «configuracion» finds Configuración.
fn start_menu_matches(title string, query string) bool {
	if query.len == 0 {
		return true
	}
	mut start := 0
	for start < title.len {
		mut t := start
		mut q := 0
		for q < query.len && t < title.len {
			title_rune, title_size := next_rune(title, t)
			query_rune, query_size := next_rune(query, q)
			if start_menu_fold(title_rune) != start_menu_fold(query_rune) {
				break
			}
			t += title_size
			q += query_size
		}
		if q >= query.len {
			return true
		}
		_, size := next_rune(title, start)
		start += size
	}
	return false
}

// start_menu_fold maps a letter to its lower-case, unaccented form for the
// scripts the desktop's languages use.
@[inline]
fn start_menu_fold(r u32) u32 {
	if r < 0x80 {
		return if r >= `A` && r <= `Z` { r + 32 } else { r }
	}
	if r >= 0x400 && r <= 0x45f {
		// Ё and ё search as Е and е.
		if r == 0x401 || r == 0x451 {
			return 0x435
		}
		if r >= 0x410 && r <= 0x42f {
			return r + 0x20
		}
		return if r < 0x410 { r + 0x50 } else { r }
	}
	return match r {
		0xc0, 0xc1, 0xc2, 0xc3, 0xc4, 0xc5, 0xe0, 0xe1, 0xe2, 0xe3, 0xe4, 0xe5 { u32(`a`) }
		0xc7, 0xe7 { u32(`c`) }
		0xc8, 0xc9, 0xca, 0xcb, 0xe8, 0xe9, 0xea, 0xeb { u32(`e`) }
		0xcc, 0xcd, 0xce, 0xcf, 0xec, 0xed, 0xee, 0xef { u32(`i`) }
		0xd1, 0xf1 { u32(`n`) }
		0xd2, 0xd3, 0xd4, 0xd5, 0xd6, 0xf2, 0xf3, 0xf4, 0xf5, 0xf6 { u32(`o`) }
		0xd9, 0xda, 0xdb, 0xdc, 0xf9, 0xfa, 0xfb, 0xfc { u32(`u`) }
		0xdd, 0xfd, 0xff { u32(`y`) }
		else { r }
	}
}

// While the menu is open, typing searches immediately, Backspace edits the
// query, PageUp/PageDown browse results, Return launches the first visible
// result and Escape dismisses the menu.
fn (mut d Desktop) start_menu_key_input(keys string) {
	if keys.len > 0 { d.start_menu_power_open = false }
	for i := 0; i < keys.len; i++ {
		if keys[i] == 0x1b && i + 3 < keys.len && keys[i + 1] == `[` && keys[i + 3] == `~`
			&& (keys[i + 2] == `5` || keys[i + 2] == `6`) {
			d.change_start_menu_page(if keys[i + 2] == `5` { -1 } else { 1 })
			i += 3
			continue
		}
		ch := keys[i]
		match ch {
			0x1b {
				d.close_start_menu()
				return
			}
			8, 127 {
				if d.start_menu_query.len > 0 {
					d.start_menu_query.delete_last()
					d.start_menu_page = 0
					d.start_menu_searching = true
					d.dirty = true
				}
			}
			`\n`, `\r` {
				if d.start_menu_query.len == 0 {
					continue
				}
				page := d.start_menu_current_page()
				d.start_menu_page = page.page
				mut slot := 0
				for index in 0 .. desktop_menu_count() {
					if !desktop_menu_matches(index, d.start_menu_query_text()) { continue }
					if slot == page.first {
						d.close_start_menu()
						d.launch_menu_app(index)
						return
					}
					slot++
				}
			}
			else {
				if ch >= 0x20 && ch < 0x7f && d.start_menu_query.len < start_menu_max_query {
					d.start_menu_query << ch
					d.start_menu_page = 0
					d.start_menu_searching = true
					d.start_menu_all_apps = false
					d.dirty = true
				}
			}
		}
	}
}

fn (mut d Desktop) handle_start_action(action string) {
	if action != action_start_power { d.start_menu_power_open = false }
	match action {
		action_start_switch_user { d.switch_login_user() }
		action_start_panel, action_start_search, action_start_power_panel {
			d.start_menu_searching = action == action_start_search
			d.dirty = true
		}
		action_start_previous { d.change_start_menu_page(-1) }
		action_start_next { d.change_start_menu_page(1) }
		action_start_all {
			d.start_menu_query.clear()
			d.start_menu_page = 0
			d.start_menu_all_apps = true
			d.start_menu_searching = false
			d.dirty = true
		}
		action_start_back {
			d.start_menu_query.clear()
			d.start_menu_page = 0
			d.start_menu_all_apps = false
			d.dirty = true
		}
		action_start_system {
			d.close_start_menu()
			id := d.spawn('System', .system, 170, 80, 372, 232)
			index := d.window_index(id) or { return }
			d.clamp_to_screen(index)
		}
		action_start_recent {
			d.set_start_menu_recent(start_recent_all)
		}
		action_start_recent_back {
			d.set_start_menu_recent(start_recent_none)
		}
		action_start_documents {
			d.close_start_menu()
			files_index := shortcut_app_index_named('vinix-files')
			documents := user_folder_path('Documents')
			ensure_directory(documents) or {}
			d.open_path_in_app(files_index, documents)
			unsafe { documents.free() }
		}
		action_start_files, action_start_settings, action_start_terminal, action_start_activity {
			index := match action {
				action_start_files { 0 }
				action_start_terminal { 3 }
				action_start_settings { 4 }
				action_start_activity { 5 }
				else { -1 }
			}
			d.close_start_menu()
			d.launch_index(index)
		}
		action_start_welcome {
			d.close_start_menu()
			id := d.spawn('Welcome', .welcome, 150, 60, 396, 244)
			index := d.window_index(id) or { return }
			d.clamp_to_screen(index)
		}
		action_start_shutdown {
			d.close_start_menu()
			d.request_power_off()
		}
		action_start_restart {
			d.close_start_menu()
			d.request_restart()
		}
		action_start_sleep {
			// The machine sleeps after the frame that takes the menu down, so
			// what it wakes to is the desktop and not the menu.
			d.close_start_menu()
			d.request_sleep()
		}
		action_start_pictures, action_start_music, action_start_computer,
		action_start_network, action_start_defaults, action_start_connect,
		action_start_printers, action_start_run, action_start_logoff, action_start_power {
			d.handle_luna_start_action(action)
		}
		else {
			if action.starts_with('start.package.') {
				id := unsafe { tos(action.str + 'start.package.'.len, action.len - 'start.package.'.len).clone() }
				defer { unsafe { id.free() } }
				d.close_start_menu()
				d.launch_package(id, '')
			} else if action.starts_with(action_start_launch_prefix) {
				index := action[action_start_launch_prefix.len..].int()
				d.close_start_menu()
				d.launch_index(index)
			} else if action.starts_with(action_start_jump_prefix) {
				// A click on the arrow does what resting on it does.
				d.set_start_menu_recent(action[action_start_jump_prefix.len..].int())
			} else if action.starts_with(action_start_recent_prefix) {
				d.open_start_recent_item(action[action_start_recent_prefix.len..].int())
			}
		}
	}
}

// open_start_recent_item opens a history entry with the program that
// recorded it, in a new window of that program.
fn (mut d Desktop) open_start_recent_item(slot int) {
	if slot < 0 || slot >= d.start_menu_recent_items.len {
		return
	}
	item := d.start_menu_recent_items[slot]
	app := shortcut_app_index_named(item.app)
	path := item.path.clone()
	d.close_start_menu()
	if app >= 0 {
		d.open_path_in_app(app, path)
	}
	unsafe { path.free() }
}
