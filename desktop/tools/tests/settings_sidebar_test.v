// SPDX-License-Identifier: GPL-2.0-or-later
// Settings' sidebar: every category's icon, the rows that show them, and what a
// compositor without the icons is sent.
module main

import ui2

fn sidebar_test_find(root &ui2.Element, id string) ?ui2.Element {
	if root.id == id {
		return *root
	}
	for i in 0 .. root.children.len {
		if found := sidebar_test_find(unsafe { &root.children[i] }, id) {
			return found
		}
	}
	return none
}

fn sidebar_test_images(root &ui2.Element) int {
	mut count := if root.kind == .image && root.image_path.starts_with('asset:settings_') { 1 } else { 0 }
	for i in 0 .. root.children.len {
		count += sidebar_test_images(unsafe { &root.children[i] })
	}
	return count
}

fn sidebar_test_build(mut app SettingsApp, width int, height int) !ui2.Element {
	begin_frame_elements()
	return app.build(ui2.rect(0, 0, f64(width), f64(height)))!
}

fn test_every_category_has_an_icon_of_its_own_in_category_order() {
	assert settings_category_icons.len == settings_categories.len
	assert settings_sidebar_categories.len == settings_categories.len
	mut seen := []string{}
	for index, category in settings_categories {
		assert int(category) == index
		assert category.icon() == 'asset:settings_${category}'
		assert category.icon() !in seen
		assert bundled_icon_path(category.icon())
		seen << category.icon()
	}
	assert !bundled_icon_path('asset:settings_nothing')
}

// The artwork is drawn at 20 pixels, so it has to be a multiple of that at
// both scales, and nothing of it may be cut off at the edge of the image.
fn test_category_icons_scale_evenly_and_are_not_cut_off() {
	for category in settings_categories {
		name := category.icon()['asset:'.len..]
		icon := embedded_app_icon(name)
		assert icon.width == icon.height && icon.width > 0, name
		assert icon.width % (2 * settings_icon_size) == 0, name
		last := icon.width - 1
		mut solid := 0
		for at in 0 .. icon.width {
			for pixel in [icon.pixels[at], icon.pixels[last * icon.width + at],
				icon.pixels[at * icon.width], icon.pixels[at * icon.width + last]]! {
				assert pixel >> 24 < 64, '${name} is cut off at its edge'
			}
			for x in 0 .. icon.width {
				if icon.pixels[at * icon.width + x] >> 24 > 200 {
					solid++
				}
			}
		}
		// Bold enough to read at 20 pixels: a quarter of the square or so.
		assert solid * 100 / (icon.width * icon.width) >= 18, '${name} is too faint'
		unsafe { icon.pixels.free() }
	}
}

fn test_every_category_row_shows_its_icon_where_the_compositor_has_it() {
	set_desktop_language(.en)
	for offered in [true, false] {
		app_compositor_extended = if offered {
			app_extended
		} else {
			app_extended & ~app_extended_settings_icons
		}
		for size in [[900, 600]!, [696, 388]!, [670, 388]!, [620, 388]!, [400, 300]!, [320, 200]!]! {
			width, height := size[0], size[1]
			span := settings_sidebar_span(width)
			mut app := &SettingsApp{}
			mut seen := []SettingsCategory{}
			for seen.len < settings_categories.len {
				tree := sidebar_test_build(mut app, width, height)!
				// The sidebar and the pane meet at the rule between them.
				assert tree.children[0].frame.width == span
				assert tree.children[2].frame.x == span + 1
				assert tree.children[2].frame.width == width - span - 1
				before := seen.len
				mut bottom := 0.0
				for category in settings_sidebar_categories {
					row := sidebar_test_find(unsafe { &tree }, settings_category_actions[int(category)]) or {
						continue
					}
					assert row.frame.y >= bottom
					bottom = row.frame.y + row.frame.height
					// Clear of the scroll bar, with the name inside the row.
					assert row.frame.x + row.frame.width <= span - settings_category_scrollbar_width
					label := row.children.last()
					assert label.text == category.title()
					if offered {
						assert label.frame.x + label.frame.width <= row.frame.width
						assert row.children.len == 2
						icon := row.children[0]
						assert icon.kind == .image && icon.image_path == category.icon()
						assert icon.frame.width == settings_icon_size
							&& icon.frame.height == settings_icon_size
						assert icon.frame.x + icon.frame.width <= label.frame.x
						assert row.native_style == (category != app.category)
					} else {
						assert sidebar_test_images(unsafe { &row }) == 0
					}
					if category !in seen {
						seen << category
					}
				}
				free_tree(tree)
				assert seen.len > before, 'stuck at ${before} categories'
				app.pointer_event(.scroll, .no_button, -1, span - 20, settings_category_top + 4, width,
					height)
			}
			app.close_app()
			unsafe { free(app) }
		}
	}
	app_compositor_extended = app_extended
}

// Settings opens at a window with room for every name, and a pane as wide as it
// was before there were icons; a smaller window takes from the sidebar first.
fn test_the_sidebar_gives_way_before_the_pane() {
	mut opens := 0
	for factory in available_apps {
		if factory.title == 'Settings' {
			opens = factory.width
		}
	}
	assert settings_sidebar_span(opens) == settings_icon_sidebar_width
	assert opens - settings_sidebar_span(opens) - 1 == settings_pane_width
	assert settings_sidebar_span(1200) == settings_icon_sidebar_width
	assert settings_sidebar_span(670) == 670 - 1 - settings_pane_width
	assert settings_sidebar_span(620) == settings_icon_sidebar_narrow
	assert settings_sidebar_span(100) == settings_icon_sidebar_narrow
	app_compositor_extended = app_extended & ~app_extended_settings_icons
	assert settings_sidebar_span(opens) == settings_sidebar_width
	app_compositor_extended = app_extended
}

// The scroll bar is at the sidebar's edge, which the icons move.
fn test_the_wider_sidebar_takes_the_pointer_as_far_as_it_reaches() {
	for width in [696, 400] {
		mut app := &SettingsApp{}
		span := settings_sidebar_span(width)
		tree := sidebar_test_build(mut app, width, 388)!
		free_tree(tree)
		app.pointer_event(.scroll, .no_button, -1, span, 100, width, 388)
		assert app.category_offset == 0
		app.pointer_event(.scroll, .no_button, -1, span - 1, 100, width, 388)
		assert app.category_offset > 0
		app.category_offset = 0
		// A press in the list beside the bar is a category's, not the bar's.
		app.pointer_event(.down, .left, 0, span - settings_category_scrollbar_width - 1, 380, width,
			388)
		assert !app.pointer_moves_matter() && app.category_offset == 0
		app.pointer_event(.down, .left, 0, span - 4, 370, width, 388)
		assert app.pointer_moves_matter() && app.category_offset > 0
		app.pointer_event(.up, .left, 0, span - 4, 370, width, 388)
		app.close_app()
		unsafe { free(app) }
	}
}

// Search results show the icon of the category they open.
fn test_search_results_show_their_categorys_icon() {
	set_desktop_language(.en)
	defer { app_compositor_extended = app_extended }
	mut app := &SettingsApp{}
	defer {
		app.close_app()
		unsafe { free(app) }
	}
	app.key_input('\x06')
	app.paste_input('brightness')
	assert app.search_count > 0
	category := settings_search_entries[app.search_results[0]].category
	for offered in [true, false] {
		app_compositor_extended = if offered {
			app_extended
		} else {
			app_extended & ~app_extended_settings_icons
		}
		tree := sidebar_test_build(mut app, 696, 388)!
		result := sidebar_test_find(unsafe { &tree }, settings_search_actions[0]) or { panic('no result') }
		assert sidebar_test_images(unsafe { &result }) == if offered { 1 } else { 0 }
		if offered {
			assert result.children[0].image_path == category.icon()
		}
		free_tree(tree)
	}
}

fn test_category_names_fit_beside_their_icons_in_every_language() {
	d := Desktop{
		fonts: load_fonts_for_scale(1)
	}
	defer { set_desktop_language(.en) }
	room := settings_category_label_width(settings_icon_sidebar_width - settings_category_scrollbar_width)
	for language in desktop_languages {
		set_desktop_language(language)
		for category in settings_categories {
			for bold in [false, true] {
				face := d.face_for(ui2.TextStyle{ size: 13, bold: bold })
				width := face.text_width(category.title())
				assert width <= room, '${category.title()} is ${width} wide'
			}
		}
	}
}

// The compositor draws the icon a row names, over the row's highlight.
fn test_the_compositor_draws_the_icons() {
	for scale in [1, 2] {
		mut app := &SettingsApp{}
		mut d := Desktop{
			canvas: new_scaled_canvas(720, 470, 720 * scale, 470 * scale, scale)
			fonts:  load_fonts_for_scale(scale)
		}
		d.tray.preferences_loaded = true
		d.apps << NativeApp(app)
		id := d.spawn('Settings', .app, 10, 10, 696, 410)
		index := d.window_index(id) or { panic('no window') }
		d.windows[index].app_index = 0
		begin_frame_elements()
		tree := d.build_tree()
		d.render(tree)
		free_tree(tree)
		for slot in 0 .. 10 {
			path := settings_sidebar_categories[slot].icon()
			mut drawn := false
			for entry in d.sized_icons {
				if entry.path == path && !entry.missing && entry.icon.width == settings_icon_size * scale {
					drawn = true
				}
			}
			assert drawn, path
		}
		d.drop_sized_icons()
	}
}
