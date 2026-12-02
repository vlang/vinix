// SPDX-License-Identifier: GPL-2.0-or-later
module main

import math
import ui2

const mobile_taskbar_height = 72
const mobile_shortcut_height = 102
const mobile_shortcut_gap = 8
const mobile_shortcut_icon = 52
const mobile_clock_height = 100

fn (d &Desktop) mobile_layout() bool {
	return desktop_phone_display(d.canvas.physical_width, d.canvas.physical_height)
}

struct MobileShortcutGrid {
	left    int
	top     int
	width   int
	columns int
	rows    int
}

fn (d &Desktop) mobile_shortcut_grid() MobileShortcutGrid {
	if !d.mobile_layout() {
		return MobileShortcutGrid{}
	}
	available := math.max(1, d.canvas.width - 40)
	columns := math.min(4, math.max(1, (available + mobile_shortcut_gap) / 106))
	width := (available + mobile_shortcut_gap) / columns - mobile_shortcut_gap
	top := math.min(224, d.canvas.height / 5)
	return MobileShortcutGrid{
		left:    (d.canvas.width - (columns * width + (columns - 1) * mobile_shortcut_gap)) / 2
		top:     top
		width:   width
		columns: columns
		rows:    math.max(0, (d.canvas.height - mobile_taskbar_height - top) / (mobile_shortcut_height + mobile_shortcut_gap))
	}
}

fn (grid MobileShortcutGrid) slot_at(x int, y int) ?int {
	if x < grid.left || y < grid.top {
		return none
	}
	column := (x - grid.left) / (grid.width + mobile_shortcut_gap)
	row := (y - grid.top) / (mobile_shortcut_height + mobile_shortcut_gap)
	if column >= grid.columns || row >= grid.rows {
		return none
	}
	slot := row * grid.columns + column
	if slot >= available_apps.len {
		return none
	}
	return slot
}

fn (mut d Desktop) fit_mobile_window(index int) {
	mut window := &d.windows[index]
	width := d.canvas.width
	height := desktop_usable_height(d.canvas.height, d.taskbar_height())
	window.width = math.min(window.width, width)
	window.height = math.min(window.height, height)
	window.x = math.max(0, math.min(window.x, width - window.width))
	window.y = math.max(0, math.min(window.y, height - window.height))
	window.restore_width = math.min(window.restore_width, width)
	window.restore_height = math.min(window.restore_height, height)
	window.restore_x = math.max(0, math.min(window.restore_x, width - window.restore_width))
	window.restore_y = math.max(0, math.min(window.restore_y, height - window.restore_height))
}

fn (d &Desktop) mobile_clock_top() int {
	return math.max(0, (d.mobile_shortcut_grid().top - mobile_clock_height) / 2)
}

fn (d &Desktop) mobile_clock_element() ui2.Element {
	width := f64(d.canvas.width)
	return ui2.view('desktop.clock', ui2.rect(0, f64(d.mobile_clock_top()), width, mobile_clock_height),
		ui2.BoxStyle{ transparent: true }, [
			ui2.label('clock.time', d.taskbar_clock_time, ui2.rect(0, 0, width, 68),
				ui2.TextStyle{ color: 0xffffff, size: 42, align: .center, shadow: true }),
			ui2.label('clock.date', d.taskbar_clock_date, ui2.rect(0, 68, width, 27),
				ui2.TextStyle{ color: 0xffffff, size: 16, align: .center, shadow: true }),
		])
}

fn (d &Desktop) mobile_taskbar_element() ui2.Element {
	width := d.canvas.width
	theme := d.taskbar_theme()
	mut children := frame_elements(3)
	for index, action in [action_start_toggle, action_show_desktop, action_window_overview]! {
		label, icon, active := match action {
			action_start_toggle { tr('start.button'), 'builtin:vinix', d.start_menu_open }
			action_show_desktop {
				tr('tray.show_desktop'), 'builtin:toolbar_monitor', d.show_desktop.active
			}
			else { tr('desktop.overview.title'), 'builtin:overview', d.overview.active }
		}
		left := 8 + (width - 16) * index / 3
		right := 8 + (width - 16) * (index + 1) / 3
		children << ui2.button_with_image(action, label, icon,
			ui2.rect(f64(left + 4), 8, f64(math.max(1, right - left - 8)), 56),
			ui2.BoxStyle{
				bg:     if active || d.hover == action {
					theme.taskbar_item_hover
				} else {
					theme.taskbar_item_bg
				}
				radius: 14
			}, ui2.TextStyle{
				color: theme.taskbar_text_active
				size:  14
				align: .center
			})
	}
	return ui2.view(taskbar_id, ui2.rect(0, f64(d.canvas.height - mobile_taskbar_height),
		f64(width), mobile_taskbar_height), ui2.BoxStyle{ bg: theme.taskbar_bg }, children)
}

const mobile_start_footer = 62

fn (d &Desktop) mobile_start_menu_rect() ui2.Rect {
	height := math.min(680, d.canvas.height - d.taskbar_height() - 12)
	return ui2.rect(12, f64(d.canvas.height - d.taskbar_height() - height),
		f64(d.canvas.width - 24), f64(height))
}

fn (mut d Desktop) mobile_start_menu_element() ui2.Element {
	frame := d.mobile_start_menu_rect()
	width := int(frame.width)
	pane_height := int(frame.height) - mobile_start_footer
	mut children := frame_elements(5)
	children << d.start_menu_program_pane(8, 6, width - 16, pane_height)
	actions := [action_start_sleep, action_start_restart, action_start_shutdown]!
	first := if d.idle.sleep_available { 0 } else { 1 }
	count := actions.len - first
	button_width := (width - 24 - (count - 1) * 8) / count
	for i in 0 .. count {
		action := actions[first + i]
		title := match action {
			action_start_sleep { tr('start.sleep') }
			action_start_restart { tr('start.restart') }
			else { tr('start.shut_down') }
		}
		children << d.start_menu_power_button(action, title, 12 + i * (button_width + 8),
			pane_height + 12, button_width)
	}
	return ui2.clickable_view(action_start_panel, frame, ui2.BoxStyle{
		bg:     start_menu_shell
		radius: 14
	}, children)
}
