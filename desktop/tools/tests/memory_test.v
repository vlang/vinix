// Copyright (c) 2026 Alexander Medvednikov. All rights reserved.
// Use of this source code is governed by a GPL v2 license
// that can be found in the LICENSE file.

// SPDX-License-Identifier: GPL-2.0-or-later
module main

import ui2

#include "@VMODROOT/heap_tracker.h"

fn C.vinix_heap_begin()

fn C.vinix_heap_end() u64

fn C.vinix_heap_count() u32

fn C.vinix_heap_size_at(index u32) u64

fn memory_fixture_desktop() Desktop {
	mut desktop := Desktop{
		canvas: new_canvas(1024, 768)
		fonts: load_fonts()
	}
	desktop.spawn('Welcome', .welcome, 150, 60, 396, 244)
	desktop.spawn('System', .system, 580, 60, 372, 232)

	mut browser := &FileBrowserApp{}
	browser.browser.entries = [
		FileEntry{ name: 'src', is_dir: true },
		FileEntry{ name: 'README.md', size: 32_768 },
	]
	desktop.apps << browser
	id := desktop.spawn('Files', .app, 120, 112, 460, 360)
	index := desktop.window_index(id) or { panic('missing Files window') }
	desktop.windows[index].app_index = desktop.apps.len - 1
	desktop.windows[index].icon = 'builtin:folder'

	mut activity := &ActivityApp{
		monitor: ActivityMonitor{
			rows: [
				ActivityRow{
					pid: 7
					name: 'vinix-desktop'
					pid_text: '7'
					cpu_text: '0'
					mem_text: '1.0'
				},
			]
			summary: '4 processes   12 MB of 256 MB used'
		}
	}
	desktop.apps << activity
	id2 := desktop.spawn('Activity', .app, 146, 138, 520, 400)
	index2 := desktop.window_index(id2) or { panic('missing Activity window') }
	desktop.windows[index2].app_index = desktop.apps.len - 1
	desktop.windows[index2].icon = 'builtin:activity'
	return desktop
}

fn render_and_release(mut desktop Desktop) {
	desktop.frames++
	tree := desktop.build_tree()
	desktop.render(tree)
	free_tree(tree)
}

fn measured_frame(mut desktop Desktop) u64 {
	C.vinix_heap_begin()
	render_and_release(mut desktop)
	return C.vinix_heap_end()
}

fn print_heap_sizes(label string) {
	mut sizes := map[u64]int{}
	for i in u32(0) .. C.vinix_heap_count() {
		size := C.vinix_heap_size_at(i)
		sizes[size]++
	}
	eprintln('${label}: ${sizes}')
}

fn test_loading_and_replacing_display_scale_fonts_releases_all_storage() {
	C.vinix_heap_begin()
	for scale in [1, 2, 1, 2]! {
		mut fonts := load_fonts_for_scale(scale)
		assert fonts.len == font_blobs.len / 2
		for face in fonts {
			assert face.raster_scale == scale
			assert face.raster.pixels.len == 0
			assert face.text_width('English Русский 中文 日本語') > 0
			assert face.raster.pixels.len == 0
			pixels := face.coverage()
			assert pixels.data == face.coverage().data
			// Walk every glyph, including Chinese and Japanese coverage, to
			// check that the fixed output buffer contains the complete atlas.
			mut end := face.glyphs.len * glyph_header_size
			for glyph in face.glyphs {
				assert glyph.offset == end
				end += glyph.width * glyph.height
			}
			assert end == pixels.len
		}
		free_fonts(mut fonts)
		assert fonts.len == 0
	}
	live := C.vinix_heap_end()
	if live != 0 { print_heap_sizes('font atlas allocations by size') }
	assert live == 0, 'replacing display fonts retained ${live} bytes'
}

fn test_an_idle_redraw_releases_all_temporary_allocations() {
	mut desktop := memory_fixture_desktop()
	// Allocate the wallpaper and hit-target capacity before measurement; both
	// are persistent buffers, not frame temporaries.
	render_and_release(mut desktop)
	render_and_release(mut desktop)
	for visible in 0 .. 5 {
		for i := 0; i < desktop.windows.len; i++ {
			desktop.windows[i].minimized = i >= visible
		}
		live := measured_frame(mut desktop)
		if live != 0 { print_heap_sizes('visible ${visible}') }
		assert live == 0, '${visible} visible windows retained ${live} bytes'
	}
	for i := 0; i < desktop.windows.len; i++ {
		desktop.windows[i].minimized = false
	}

	C.vinix_heap_begin()
	for _ in 0 .. 8 {
		render_and_release(mut desktop)
	}
	live := C.vinix_heap_end()
	print_heap_sizes('live allocations by size')
	assert live == 0, 'idle redraws retained ${live} bytes'
}

fn test_window_chrome_borrows_strings_when_toolbars_move_between_themes() {
	mut desktop := memory_fixture_desktop()
	// Both layouts retain different frame-pool capacities. Warm each before
	// measuring title-bar transfer and use the hit table after the tree is freed.
	for theme in [ThemeKind.default_, ThemeKind.macos]! {
		desktop.settings.theme = theme
		render_and_release(mut desktop)
	}
	C.vinix_heap_begin()
	for iteration in 0 .. 40 {
		desktop.settings.theme = if iteration % 2 == 0 { .default_ } else { .macos }
		render_and_release(mut desktop)
		mut chrome_targets := 0
		for target in desktop.targets {
			for window in desktop.windows {
				if target.action_id == window.id_close || target.action_id == window.id_titlebar {
					chrome_targets++
				}
			}
		}
		assert chrome_targets == 2 * desktop.windows.len
	}
	live := C.vinix_heap_end()
	if live != 0 { print_heap_sizes('theme window chrome allocations by size') }
	assert live == 0, 'window chrome theme redraws retained ${live} bytes'
}

// Whole frames and partial ones, the glass colour changing and a window
// moving.
fn glass_memory_frames(mut desktop Desktop) {
	for iteration in 0 .. 24 {
		desktop.settings.glass_color = iteration % glass_colors.len
		desktop.windows[0].x = 150 + iteration % 3
		render_and_release(mut desktop)
		tree := desktop.build_tree()
		desktop.render_clipped(tree, desktop.damage_clip(DamageRect{
			x:     120
			y:     96
			w:     480
			h:     304
			valid: true
		}), false)
		free_tree(tree)
	}
}

fn test_glass_redraws_keep_only_their_backdrops() {
	mut desktop := memory_fixture_desktop()
	desktop.settings.theme = .windows7
	// The first pass allocates what glass keeps: each surface's backdrop at
	// the largest size it reaches, the blur's work space, and the frame
	// pool's capacity for these layouts. None of it is a reason to allocate
	// again.
	glass_memory_frames(mut desktop)
	assert desktop.glass.allocated
	C.vinix_heap_begin()
	glass_memory_frames(mut desktop)
	live := C.vinix_heap_end()
	if live != 0 { print_heap_sizes('glass allocations by size') }
	assert live == 0, 'glass redraws retained ${live} bytes'
	// A surface that goes away gives its backdrop back: the Start menu's
	// once the menu has been shut for a whole frame, a window's once it is
	// minimized.
	backdrops := glass_memory_backdrops(&desktop)
	assert backdrops == desktop.windows.len + 1
	desktop.start_menu_open = true
	render_and_release(mut desktop)
	assert glass_memory_backdrops(&desktop) == backdrops + 1
	desktop.start_menu_open = false
	desktop.windows[1].minimized = true
	render_and_release(mut desktop)
	render_and_release(mut desktop)
	assert glass_memory_backdrops(&desktop) == backdrops - 1
	// And another theme has no use for any of them.
	desktop.settings.theme = .default_
	render_and_release(mut desktop)
	assert !desktop.glass.allocated
	assert glass_memory_backdrops(&desktop) == 0
}

fn test_luna_redraws_release_all_temporary_allocations() {
	mut desktop := memory_fixture_desktop()
	desktop.settings.theme = .windows_xp
	// Warm the frame pool for this layout, with the Start menu open and shut.
	for open in [false, true, false] {
		desktop.start_menu_open = open
		render_and_release(mut desktop)
	}
	C.vinix_heap_begin()
	for iteration in 0 .. 24 {
		// Whole frames and partial ones, a window moving, another taking the
		// focus and the Start menu opening: Luna keeps nothing between frames.
		desktop.windows[0].x = 150 + iteration % 3
		desktop.focus = desktop.windows[iteration % desktop.windows.len].id
		desktop.start_menu_open = iteration % 4 == 3
		render_and_release(mut desktop)
		tree := desktop.build_tree()
		desktop.render_clipped(tree, desktop.damage_clip(DamageRect{
			x:     120
			y:     96
			w:     480
			h:     304
			valid: true
		}), false)
		free_tree(tree)
	}
	live := C.vinix_heap_end()
	if live != 0 { print_heap_sizes('Luna allocations by size') }
	assert live == 0, 'Luna redraws retained ${live} bytes'
	assert !desktop.glass.allocated
}

// A frame with the pointer over one of the menu's rows.
fn luna_memory_hover(mut desktop Desktop, action string) {
	desktop.set_hover(action)
	render_and_release(mut desktop)
}

fn test_luna_start_menu_redraws_release_all_temporary_allocations() {
	mut desktop := memory_fixture_desktop()
	desktop.settings.theme = .windows_xp
	desktop.start_pins = [2]
	desktop.idle.sleep_available = true
	// Warm the frame pool for each of the menu's layouts before measuring.
	desktop.toggle_start_menu()
	render_and_release(mut desktop)
	desktop.start_menu_key_input('term')
	render_and_release(mut desktop)
	desktop.start_menu_key_input('\x7f\x7f\x7f\x7f')
	desktop.handle_start_action(action_start_all)
	render_and_release(mut desktop)
	desktop.handle_start_action(action_start_back)
	desktop.handle_start_action(action_start_power)
	render_and_release(mut desktop)
	desktop.handle_start_action(action_start_panel)
	desktop.start_menu_open = false
	render_and_release(mut desktop)

	C.vinix_heap_begin()
	for _ in 0 .. 4 {
		// Windows XP's menu builds three elements a row, measures its labels
		// and trims All Programs' arrow: none of it may outlive the frame.
		// The menu is shown by its flag: opening it for real reads the list of
		// packaged programs again, which is not what is measured here.
		desktop.start_menu_open = true
		render_and_release(mut desktop)
		luna_memory_hover(mut desktop, app_start_actions[2])
		luna_memory_hover(mut desktop, action_start_documents)
		luna_memory_hover(mut desktop, action_start_all)
		luna_memory_hover(mut desktop, action_start_shutdown)
		luna_memory_hover(mut desktop, action_start_toggle)
		desktop.handle_start_action(action_start_power)
		render_and_release(mut desktop)
		luna_memory_hover(mut desktop, action_start_restart)
		desktop.handle_start_action(action_start_panel)
		desktop.set_hover('')
		desktop.handle_start_action(action_start_search)
		render_and_release(mut desktop)
		desktop.start_menu_key_input('term')
		render_and_release(mut desktop)
		desktop.start_menu_key_input('\x7f\x7f\x7f\x7f')
		desktop.handle_start_action(action_start_all)
		render_and_release(mut desktop)
		desktop.handle_start_action(action_start_back)
		tree := desktop.build_tree()
		desktop.render_clipped(tree, desktop.damage_clip(DamageRect{
			x:     0
			y:     300
			w:     480
			h:     468
			valid: true
		}), false)
		free_tree(tree)
		desktop.handle_start_action(action_start_panel)
		desktop.start_menu_open = false
		render_and_release(mut desktop)
	}
	desktop.start_menu_open = true
	desktop.close_start_menu()
	live := C.vinix_heap_end()
	if live != 0 { print_heap_sizes('Windows XP Start menu allocations by size') }
	assert live == 0, 'the Windows XP Start menu retained ${live} bytes'
}

fn test_luna_taskbar_redraws_release_all_temporary_allocations() {
	mut desktop := memory_fixture_desktop()
	desktop.settings.theme = .windows_xp
	desktop.settings.keyboard_layouts = 3
	desktop.pinned_apps = [0, 3]
	task := desktop.windows[0].id_task
	// Warm the frame pool for the bar's layouts before measuring.
	render_and_release(mut desktop)
	luna_memory_hover(mut desktop, task)
	luna_memory_hover(mut desktop, taskbar_pin_actions[0])
	desktop.set_hover('')
	render_and_release(mut desktop)

	C.vinix_heap_begin()
	for iteration in 0 .. 12 {
		// Windows XP's bar measures its clock, gives what is pinned a slot
		// and an icon of its own and draws its buttons a row at a time: none
		// of it may outlive the frame, nor may finding a slot for a drag.
		luna_memory_hover(mut desktop, task)
		luna_memory_hover(mut desktop, taskbar_pin_actions[0])
		luna_memory_hover(mut desktop, action_tray_overflow)
		luna_memory_hover(mut desktop, action_window_overview)
		desktop.set_hover('')
		desktop.focus = desktop.windows[iteration % desktop.windows.len].id
		layout := desktop.taskbar_layout(desktop.windows.len + 2)
		assert layout.item_width > 0 && desktop.taskbar_quick_count() == 2
		under := desktop.taskbar_entry_under(layout.entries_left + iteration * 40) or {
			panic('no entry under the pointer')
		}
		assert under.id.len > 0
		tree := desktop.build_tree()
		desktop.render_clipped(tree, desktop.damage_clip(DamageRect{
			x:     0
			y:     768 - taskbar_height - 4
			w:     1024
			h:     taskbar_height + 4
			valid: true
		}), false)
		free_tree(tree)
	}
	live := C.vinix_heap_end()
	if live != 0 { print_heap_sizes('Windows XP taskbar allocations by size') }
	assert live == 0, 'the Windows XP taskbar retained ${live} bytes'
}

fn glass_memory_backdrops(desktop &Desktop) int {
	mut count := 0
	for slot in desktop.glass.slots {
		if slot.raw != unsafe { nil } {
			count++
		}
	}
	return count
}

fn test_files_child_paths_preserve_root_and_trailing_separator_semantics() {
	for index, directory in ['/', '/home/user', '/home/user/']! {
		path := files_child_path(directory, 'café 日本語.txt')
		assert path == if index == 0 { '/café 日本語.txt' } else { '/home/user/café 日本語.txt' }
		unsafe { path.free() }
	}
}

fn test_start_menu_search_and_redraw_release_temporary_allocations() {
	mut desktop := memory_fixture_desktop()
	// Warm the persistent frame pools for both menu layouts before measuring.
	desktop.toggle_start_menu()
	render_and_release(mut desktop)
	desktop.start_menu_key_input('term')
	render_and_release(mut desktop)
	// 'ter' also finds Color Meter, whose icon is drawn once and kept.
	desktop.start_menu_key_input('\x7f')
	render_and_release(mut desktop)
	desktop.close_start_menu()

	desktop.toggle_start_menu()
	C.vinix_heap_begin()
	desktop.start_menu_key_input('term')
	for _ in 0 .. 8 {
		render_and_release(mut desktop)
	}
	desktop.start_menu_key_input('\x7f')
	render_and_release(mut desktop)
	desktop.close_start_menu()
	live := C.vinix_heap_end()
	if live != 0 {
		print_heap_sizes('Start menu allocations by size')
	}
	assert live == 0, 'Start menu retained ${live} bytes'
}

fn test_idle_compositor_poll_releases_all_temporary_allocations() {
	mut desktop := memory_fixture_desktop()
	// The production loop executes these calls even when no redraw is needed.
	// Keep them under the heap tracker independently from tree construction so
	// a quiet desktop cannot leak through interface dispatch or window scans.
	desktop.poll_apps()
	C.vinix_heap_begin()
	for _ in 0 .. 100 {
		desktop.poll_apps()
		desktop.update_switcher()
	}
	live := C.vinix_heap_end()
	if live != 0 {
		print_heap_sizes('idle compositor poll allocations by size')
	}
	assert live == 0, 'idle compositor polls retained ${live} bytes'
}

fn test_activity_samples_release_replaced_rows() {
	mut monitor := ActivityMonitor{}
	mut header := ActivityTable{
		total: 1
		total_memory: 256 * 1024 * 1024
		free_memory: 192 * 1024 * 1024
		sample_ns: 1_000_000_000
	}
	mut record := ActivitySample{
		pid: 7
		memory_bytes: 1024 * 1024
		cpu_time_ns: 10_000_000
	}
	name := '/bin/vinix-desktop[7]'
	for index := 0; index < name.len && index < activity_name_len - 1; index++ {
		record.name[index] = name[index]
	}
	monitor.apply_snapshot(&header, &record, 1)
	assert monitor.rows[0].mem_text == '1.0 MB'

	C.vinix_heap_begin()
	for _ in 0 .. 100 {
		header.sample_ns += 1_000_000_000
		record.cpu_time_ns += 25_000_000
		monitor.apply_snapshot(&header, &record, 1)
	}
	monitor.free_rows()
	live := C.vinix_heap_end()
	if live != 0 {
		print_heap_sizes('activity allocations by size')
	}
	assert live == 0, 'activity samples retained ${live} bytes'
}

fn test_activity_device_layout_stays_fixed_across_compilers() {
	assert sizeof(ActivityTable) == 40
	assert sizeof(ActivitySample) == 96
}

fn test_remote_application_trees_release_copied_strings_and_arrays() {
	root := ui2.screen(0x102030, [
		ui2.clickable_view('panel', ui2.rect(0, 0, 320, 200), ui2.BoxStyle{
			bg: 0xffffff
		}, [
			ui2.label('title', 'Separate process', ui2.rect(8, 8, 200, 20), ui2.TextStyle{
				color: 0x111111
				font_family: 'mono'
			}),
		]),
	])
	mut encoded := []u8{}
	encode_app_element(root, mut encoded)!
	free_tree(root)

	mut desktop := Desktop{}
	// The hit-target array is a persistent compositor buffer. Warm its capacity
	// before measuring the per-frame remote action copies.
	warm := decode_app_tree(encoded)!
	desktop.record_target(&warm.children[0], 0, 0, 320, 200)
	free_tree(warm)
	desktop.clear_hit_targets()
	C.vinix_heap_begin()
	for _ in 0 .. 100 {
		decoded := decode_app_tree(encoded)!
		desktop.record_target(&decoded.children[0], 0, 0, 320, 200)
		free_tree(decoded)
		assert desktop.hit_action(10, 10) == 'panel'
		desktop.clear_hit_targets()
	}
	live := C.vinix_heap_end()
	if live != 0 {
		print_heap_sizes('remote application tree allocations by size')
	}
	assert live == 0, 'remote application trees retained ${live} bytes'
	unsafe { encoded.free() }
}

fn test_compiled_calculator_vml_releases_every_frame_allocation() {
	mut calculator := new_calculator_app()
	defer { calculator.close_app() }
	warm := calculator.build(ui2.rect(0, 0, window_width, window_height))!
	free_tree(warm)

	C.vinix_heap_begin()
	for _ in 0 .. 100 {
		frame := calculator.build(ui2.rect(0, 0, window_width, window_height))!
		free_tree(frame)
	}
	live := C.vinix_heap_end()
	if live != 0 {
		print_heap_sizes('compiled Calculator VML allocations by size')
	}
	assert live == 0, 'compiled Calculator VML retained ${live} bytes'
}

fn element_exists(root ui2.Element, id string) bool {
	if root.id == id {
		return true
	}
	for child in root.children {
		if element_exists(child, id) {
			return true
		}
	}
	return false
}

fn test_desktop_redraw_releases_default_stylesheets() {
	mut desktop := Desktop{canvas: new_canvas(1024, 768)}
	desktop.spawn('System', .system, 580, 60, 372, 232)
	for _ in 0 .. 3 { free_tree(desktop.build_tree()) }
	C.vinix_heap_begin()
	for frame in 0 .. 40 {
		desktop.hover = app_shortcut_actions[frame % available_apps.len]
		free_tree(desktop.build_tree())
	}
	live := C.vinix_heap_end()
	assert live == 0, 'desktop redraws retained ${live} bytes in ${C.vinix_heap_count()} allocations'
}

fn test_calculator_frames_borrow_cached_stylesheets() {
	mut app := new_calculator_app()
	free_tree(app.build(ui2.rect(0, 0, 320, 420))!)
	C.vinix_heap_begin()
	for _ in 0 .. 40 {
		free_tree(app.build(ui2.rect(0, 0, 320, 420))!)
		assert app.layout.children.len > 0
	}
	live := C.vinix_heap_end()
	app.close_app()
	assert live == 0, 'Calculator frames retained ${live} bytes'
}

fn test_unused_calculator_releases_placeholder_stylesheet() {
	C.vinix_heap_begin()
	mut app := new_calculator_app()
	app.close_app()
	unsafe { free(app) }
	assert C.vinix_heap_end() == 0
}

fn test_catalina_push_buttons_draw_without_allocating() {
	mut desktop := Desktop{
		canvas: new_canvas(160, 60)
	}
	desktop.settings.theme = .macos
	button := ui2.Element{
		...ui2.button('memory.push', '', ui2.rect(10, 10, 80, 24), ui2.BoxStyle{
			bg:     0xffffff
			radius: 5
		}, ui2.TextStyle{})
		native_style: true
	}
	disabled := ui2.Element{
		...button
		enabled: false
	}
	C.vinix_heap_begin()
	for _ in 0 .. 8 {
		desktop.draw_catalina_button(&button, 10, 10, 80, 24)
		desktop.draw_catalina_button(&disabled, 10, 10, 80, 24)
	}
	live := C.vinix_heap_end()
	if live != 0 { print_heap_sizes('Catalina push button allocations by size') }
	assert live == 0, 'Catalina push buttons retained ${live} bytes'
}
