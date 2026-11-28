// SPDX-License-Identifier: GPL-2.0-or-later
module main

import os
import ui2

fn commander_element(tree ui2.Element, id string) ?ui2.Element {
	if tree.id == id {
		return tree
	}
	for child in tree.children {
		if found := commander_element(child, id) {
			return found
		}
	}
	return none
}

fn commander_entry_action(browser &FileBrowser, name string) string {
	for entry in browser.entries {
		if entry.name == name {
			return entry.row_action
		}
	}
	panic('missing entry ${name}')
}

fn test_commander_panes_navigate_and_scroll_independently() ! {
	root := os.join_path(os.temp_dir(), 'vinix-files-commander-test')
	left := os.join_path(root, 'left')
	right := os.join_path(root, 'right')
	os.rmdir_all(root) or {}
	os.mkdir_all(os.join_path(left, 'child'))!
	os.mkdir_all(os.join_path(right, 'other'))!
	for index in 0 .. 22 {
		os.write_file(os.join_path(right, 'item-${index}.txt'), 'hello')!
	}
	defer { os.rmdir_all(root) or {} }

	mut app := FileBrowserApp{}
	app.settings = default_files_settings()
	app.browser.read(root.clone())
	app.handle(files_action_view_commander)!
	assert app.view_mode == .commander
	assert app.dual_left.path == root
	assert app.dual_right.path == root
	assert commander_entry_action(&app.dual_left, 'left').starts_with(files_action_pane_left_row)
	assert commander_entry_action(&app.dual_right, 'right').starts_with(files_action_pane_right_row)

	app.handle(commander_entry_action(&app.dual_left, 'left'))!
	assert app.dual_left.path == left
	assert app.dual_right.path == root
	app.handle(commander_entry_action(&app.dual_right, 'right'))!
	assert app.active_pane == 1
	assert app.dual_left.path == left
	assert app.dual_right.path == right

	tree := app.build(ui2.rect(0, 0, 700, 340))!
	commander_button := commander_element(tree, files_action_view_commander) or { panic('missing commander button') }
	list_button := commander_element(tree, files_action_view_list) or { panic('missing list button') }
	assert commander_button.image_path == 'builtin:toolbar_panes'
	assert commander_button.accessibility_value == 'selected'
	assert commander_button.frame.x < list_button.frame.x
	left_pane := commander_element(tree, files_action_pane_left) or { panic('missing left pane') }
	right_pane := commander_element(tree, files_action_pane_right) or { panic('missing right pane') }
	assert left_pane.frame.x + left_pane.frame.width == right_pane.frame.x
	assert right_pane.frame.x + right_pane.frame.width == 700
	assert app.rows_top == files_header_height() + files_pane_header_height
	free_tree(tree)

	app.pointer_event(.scroll, .no_button, -1, files_commander_pane_x(700, 1) + 30,
		app.rows_top + 15, 700, 340)
	assert app.dual_right.scroll == 2
	assert app.dual_left.scroll == 0
	app.handle(files_action_up)!
	assert app.dual_right.path == root
	assert app.dual_left.path == left
	app.handle(files_action_pane_left)!
	app.handle(files_action_up)!
	assert app.dual_left.path == root
	assert app.dual_right.path == root
}

fn test_commander_keeps_other_pane_when_changing_views() ! {
	root := os.join_path(os.temp_dir(), 'vinix-files-commander-switch-test')
	left := os.join_path(root, 'left')
	right := os.join_path(root, 'right')
	os.rmdir_all(root) or {}
	os.mkdir_all(left)!
	os.mkdir_all(right)!
	os.write_file(os.join_path(left, '.left-hidden'), 'left')!
	os.write_file(os.join_path(right, '.right-hidden'), 'right')!
	defer { os.rmdir_all(root) or {} }

	mut app := FilesContextApp{}
	app.files.settings = default_files_settings()
	app.files.browser.read(root.clone())
	app.handle_browser_action(files_action_view_commander, root)!
	assert load_files_view_mode(root) == .commander
	app.handle(commander_entry_action(&app.files.dual_left, 'left'))!
	app.handle(commander_entry_action(&app.files.dual_right, 'right'))!
	assert app.files.current_path() == right
	mut settings := default_files_settings()
	settings.show_hidden = true
	assert settings.save(root)
	app.reload_files_settings(root)
	assert commander_entry_action(&app.files.dual_left, '.left-hidden').starts_with(files_action_pane_left_row)
	assert commander_entry_action(&app.files.dual_right, '.right-hidden').starts_with(files_action_pane_right_row)
	app.create_item(.file)!
	assert os.is_file(os.join_path(right, 'New File'))
	assert commander_entry_action(&app.files.dual_right, 'New File').starts_with(files_action_pane_right_row)
	assert app.files.dual_left.path == left
	app.clear_rename()
	os.write_file(os.join_path(left, 'arrived.txt'), 'moved')!
	app.refresh_to(right.clone())
	assert commander_entry_action(&app.files.dual_left, 'arrived.txt').starts_with(files_action_pane_left_row)
	app.key_input('\t')
	assert app.files.active_pane == 0
	assert app.files.current_path() == left
	app.handle_browser_action(files_action_view_list, root)!
	assert app.files.browser.path == left
	app.files.navigate_to(root)
	app.handle_browser_action(files_action_view_commander, root)!
	assert app.files.dual_left.path == root
	assert app.files.dual_right.path == right

	mut reopened := FilesContextApp{}
	reopened.files.browser.read(root.clone())
	reopened.restore_files_view_mode(root)
	assert reopened.files.view_mode == .commander
	assert reopened.files.dual_left.path == root
	assert reopened.files.dual_right.path == root
}

fn test_files_toolbar_is_borderless_icons_round_one_view_switcher() ! {
	root := os.join_path(os.temp_dir(), 'vinix-files-toolbar-test')
	os.rmdir_all(root) or {}
	os.mkdir_all(os.join_path(root, 'child'))!
	defer { os.rmdir_all(root) or {} }

	mut app := FileBrowserApp{}
	app.settings = default_files_settings()
	app.browser.read(root.clone())
	tree := app.build(ui2.rect(0, 0, 700, 340))!
	back := commander_element(tree, files_action_back) or { panic('missing Back') }
	forward := commander_element(tree, files_action_forward) or { panic('missing Forward') }
	up := commander_element(tree, files_action_up) or { panic('missing Up') }
	settings := commander_element(tree, files_action_settings) or { panic('missing settings') }
	info := commander_element(tree, files_action_info) or { panic('missing Get Info') }
	// Nothing to go back or forward to yet; the folder has a parent.
	assert !back.enabled && !forward.enabled && up.enabled
	for button in [back, forward, up, settings, info] {
		assert button.box.transparent && button.native_style
		assert button.text == '' && button.image_path.starts_with('builtin:toolbar_')
		assert button.tooltip.len > 0 && button.accessibility_label == button.tooltip
	}
	assert back.frame.x < forward.frame.x && forward.frame.x < up.frame.x
	path := app.current_path()
	mut path_left := 0
	for child in tree.children {
		if child.text == path {
			path_left = int(child.frame.x)
		}
	}
	assert path_left == files_path_left
	assert up.frame.x + up.frame.width < path_left
	// The views share one groove; only the chosen one has a face.
	commander := commander_element(tree, files_action_view_commander) or { panic('missing commander') }
	list := commander_element(tree, files_action_view_list) or { panic('missing list') }
	columns := commander_element(tree, files_action_view_columns) or { panic('missing columns') }
	assert list.accessibility_value == 'selected' && !list.box.transparent && !list.native_style
	assert commander.box.transparent && commander.native_style
	assert columns.box.transparent && columns.native_style
	assert list.frame.x == commander.frame.x + commander.frame.width
	assert columns.frame.x == list.frame.x + list.frame.width
	views_x := files_toolbar_views_x(700)
	assert int(commander.frame.x) == views_x + files_segment_inset
	assert int(columns.frame.x + columns.frame.width) == views_x + files_segment_track_width - files_segment_inset
	assert settings.frame.x > columns.frame.x + columns.frame.width
	assert int(info.frame.x + info.frame.width) == 700 - files_toolbar_back_x
	free_tree(tree)

	app.handle(app.browser.entries[0].row_action)!
	app.handle(files_action_view_columns)!
	moved := app.build(ui2.rect(0, 0, 700, 340))!
	moved_back := commander_element(moved, files_action_back) or { panic('missing Back') }
	moved_columns := commander_element(moved, files_action_view_columns) or { panic('missing columns') }
	assert moved_back.enabled
	assert !moved_columns.box.transparent && moved_columns.accessibility_value == 'selected'
	free_tree(moved)
}

fn test_files_toolbar_falls_back_for_a_compositor_without_its_glyphs() ! {
	root := os.join_path(os.temp_dir(), 'vinix-files-toolbar-older-test')
	os.rmdir_all(root) or {}
	os.mkdir_all(root)!
	defer {
		app_compositor_extended = app_extended
		os.rmdir_all(root) or {}
	}
	mut app := FileBrowserApp{}
	app.settings = default_files_settings()
	app.browser.read(root.clone())
	app_compositor_extended = app_extended & ~app_extended_toolbar_glyphs
	tree := app.build(ui2.rect(0, 0, 700, 340))!
	back := commander_element(tree, files_action_back) or { panic('missing Back') }
	list := commander_element(tree, files_action_view_list) or { panic('missing list') }
	settings := commander_element(tree, files_action_settings) or { panic('missing settings') }
	info := commander_element(tree, files_action_info) or { panic('missing Get Info') }
	assert back.image_path == 'builtin:arrow_left'
	assert list.image_path == 'builtin:list_view'
	assert settings.image_path == 'builtin:finder_gear'
	assert info.image_path == '' && info.text == tr('files.info.symbol')
	assert info.accessibility_label == tr('files.info.title')
	free_tree(tree)
}

fn test_toolbar_glyphs_stay_inside_their_square() {
	for scale in [1, 2] {
		for glyph in [toolbar_glyph_back, toolbar_glyph_forward, toolbar_glyph_up, toolbar_glyph_list,
			toolbar_glyph_columns, toolbar_glyph_panes, toolbar_glyph_gear, toolbar_glyph_info] {
			mut canvas := new_scaled_canvas(28, 24, 28 * scale, 24 * scale, scale)
			canvas.clear(0xffffff)
			canvas.draw_toolbar_glyph(glyph, 0, 0, 28, 24, 0x000000)
			mut inked := 0
			for y in 0 .. 24 * scale {
				for x in 0 .. 28 * scale {
					pixel := unsafe { canvas.pixels[y * canvas.stride + x] } & 0xffffff
					if pixel == 0xffffff {
						continue
					}
					inked++
					// The 16-pixel square is centred: 6 pixels at the sides, 4 above and below.
					assert x >= 6 * scale && x < 22 * scale && y >= 4 * scale && y < 20 * scale
				}
			}
			assert inked > 12 * scale * scale
			unsafe { free(canvas.pixels) }
		}
	}
	// The gear has a hole in the middle, which a plain disc would not.
	mut canvas := new_scaled_canvas(28, 24, 56, 48, 2)
	canvas.clear(0xffffff)
	canvas.draw_toolbar_glyph(toolbar_glyph_gear, 0, 0, 28, 24, 0x000000)
	assert unsafe { canvas.pixels[24 * canvas.stride + 28] } & 0xffffff == 0xffffff
	assert unsafe { canvas.pixels[24 * canvas.stride + 28 + 7] } & 0xffffff == 0
	unsafe { free(canvas.pixels) }
}
