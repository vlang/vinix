// SPDX-License-Identifier: GPL-2.0-or-later
module main

fn mobile_test_desktop() Desktop {
	return Desktop{
		canvas: Canvas{
			width:           540
			height:          1200
			physical_width:  1080
			physical_height: 2400
			scale:           2
		}
	}
}

fn test_phone_scale_and_responsive_shortcut_hit_testing() {
	assert desktop_default_scale(1080, 2400) == desktop_scale_200
	assert desktop_default_scale(1280, 1024) == 1
	assert desktop_default_scale(2560, 1600) == 2
	assert !desktop_phone_display(1440, 1500)
	desktop := mobile_test_desktop()
	grid := desktop.mobile_shortcut_grid()
	assert grid.columns == 4
	assert grid.left >= 0
	assert grid.top + grid.rows * (mobile_shortcut_height + mobile_shortcut_gap) <=
		desktop.canvas.height - desktop.taskbar_height()
	pitch := grid.width + mobile_shortcut_gap
	assert desktop.shortcut_slot_at(grid.left + pitch, grid.top) or { -1 } == 1
	assert desktop.shortcut_slot_at(grid.left, grid.top + mobile_shortcut_height + mobile_shortcut_gap) or { -1 } == 4
	assert desktop.shortcut_slot_at(0, grid.top) == none
	assert desktop.shortcut_slot_at(grid.left, desktop.canvas.height - 1) == none
}

fn test_phone_navigation_and_start_menu_share_the_work_area() {
	mut desktop := mobile_test_desktop()
	assert desktop.theme().title_height > default_title_height
	begin_frame_elements()
	bar := desktop.taskbar_element()
	assert int(bar.frame.y + bar.frame.height) == desktop.canvas.height
	assert bar.children.len == 3
	assert bar.children[0].id == action_start_toggle
	assert bar.children[1].id == action_show_desktop
	assert bar.children[2].id == action_window_overview
	for button in bar.children {
		assert button.frame.height >= 48
		assert button.frame.x + button.frame.width <= bar.frame.width
	}
	free_tree(bar)

	desktop.start_menu_all_apps = true
	begin_frame_elements()
	menu := desktop.start_menu_element()
	assert menu.frame.x >= 0
	assert int(menu.frame.x + menu.frame.width) <= desktop.canvas.width
	assert menu.frame.y >= 0
	assert menu.frame.y + menu.frame.height == bar.frame.y
	assert int(menu.children[0].frame.height) == desktop.start_menu_pane_height()
	page := desktop.start_menu_current_page()
	assert page.row_height == 44 && page.controls_height == 44
	assert page.pages > 1
	for button in menu.children[1..] {
		assert button.frame.height == 44
		assert button.frame.y + button.frame.height <= menu.frame.height
	}
	free_tree(menu)
}

fn test_phone_windows_fit_without_changing_landscape_placement() {
	mut desktop := mobile_test_desktop()
	id := desktop.spawn('Large', .system, 580, 100, 900, 1800)
	index := desktop.window_index(id) or { panic('missing mobile window') }
	window := desktop.windows[index]
	assert window.x == 0 && window.y == 0
	assert window.width == 540 && window.height == 1200 - mobile_taskbar_height
	assert window.restore_width <= 540
	desktop.canvas = Canvas{ width: 1440, height: 900, physical_width: 1440, physical_height: 900 }
	assert !desktop.mobile_layout()
	assert desktop.taskbar_height() == taskbar_height
	wide_id := desktop.spawn('Large', .system, 580, 100, 900, 680)
	wide_index := desktop.window_index(wide_id) or { panic('missing desktop window') }
	assert desktop.windows[wide_index].width == 900
	assert desktop.windows[wide_index].x == 580
}

fn test_phone_clock_repaints_its_header_when_seconds_change() {
	mut desktop := mobile_test_desktop()
	desktop.settings.clock_show_seconds = true
	desktop.update_taskbar_clock_at(1_800_000_000)
	desktop.dirty = false
	desktop.update_taskbar_clock_at(1_800_000_001)
	assert !desktop.dirty
	assert desktop.frame_damage.count == 1
	assert desktop.frame_damage.rects[0].y == desktop.mobile_clock_top()
	assert desktop.frame_damage.rects[0].h == mobile_clock_height
}
