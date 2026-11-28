// SPDX-License-Identifier: GPL-2.0-or-later
module main

import encoding.base64
import os
import ui2

fn quicklook_tree_has_action(element ui2.Element, action string) bool {
	if element.id == action {
		return true
	}
	for child in element.children {
		if quicklook_tree_has_action(child, action) {
			return true
		}
	}
	return false
}

fn quicklook_tree_has_preview_image(element ui2.Element) bool {
	if element.image_path.starts_with(vinix_preview_image_prefix) {
		return true
	}
	for child in element.children {
		if quicklook_tree_has_preview_image(child) {
			return true
		}
	}
	return false
}

fn quicklook_entry_index(entries []FileEntry, name string) int {
	for index, entry in entries {
		if entry.name == name { return index }
	}
	return -1
}

fn test_files_quicklook_text_from_list_and_column_selection() {
	root := os.join_path(os.temp_dir(), 'vinix-files-quicklook-text-test')
	os.rmdir_all(root) or {}
	os.mkdir_all(root) or { panic(err) }
	defer { os.rmdir_all(root) or {} }
	os.write_file(os.join_path(root, 'notes.py'), 'first\nsecond\nthird\n') or { panic(err) }

	mut app := FilesContextApp{}
	app.files.browser.read(root.clone())
	index := quicklook_entry_index(app.files.browser.entries, 'notes.py')
	assert index >= 0
	app.handle(app.files.browser.entries[index].row_action)!
	assert app.files.browser.selected_row == index
	app.key_input(' ')
	assert app.preview.open && app.preview.kind == .text
	assert app.preview.lines == ['first', 'second', 'third']
	assert app.preview.path == os.real_path(os.join_path(root, 'notes.py'))
	view := app.build(ui2.rect(0, 0, 700, 400))!
	assert quicklook_tree_has_action(view, files_quicklook_close)
	free_tree(view)
	app.key_input('\x1b')
	assert !app.preview.open

	app.handle(files_action_view_columns)!
	column := app.files.columns.len - 1
	row := quicklook_entry_index(app.files.columns[column].browser.entries, 'notes.py')
	assert row >= 0
	app.handle(app.files.columns[column].browser.entries[row].row_action)!
	assert app.files.columns[column].selected_row == row
	app.key_input(' ')
	assert app.preview.open && app.preview.lines[0] == 'first'
	app.key_input(' ')
	assert !app.preview.open
	app.close_app()
	app.files.free_miller_columns()
	app.files.browser.free_entries()
	unsafe {
		app.files.browser.path.free()
		app.context_path.free()
	}
}

fn test_files_quicklook_decodes_png_into_a_shared_surface() {
	root := os.join_path(os.temp_dir(), 'vinix-files-quicklook-image-test')
	os.rmdir_all(root) or {}
	os.mkdir_all(root) or { panic(err) }
	defer { os.rmdir_all(root) or {} }
	path := os.join_path(root, 'picture.png')
	// Two RGBA pixels: opaque red and half-transparent green.
	image := base64.decode('iVBORw0KGgoAAAANSUhEUgAAAAIAAAABCAYAAAD0In+KAAAAD0lEQVR4nGP4z8DwHwgbABB5A359Y87XAAAAAElFTkSuQmCC')
	os.write_file_array(path, image) or { panic(err) }
	mut preview := FilesQuickLook{}
	preview.show(path)
	assert preview.open && preview.kind == .image
	assert preview.message == ''
	assert preview.image_width == 2 && preview.image_height == 1
	surface_path := preview.surface_path.clone()
	surface := open_vinix_surface(surface_path) or { panic('preview surface was not readable') }
	assert surface.pixel(0, 0) == 0xff0000
	assert surface.pixel(1, 0) == 0x7fff7f
	surface.close()
	view := preview.build(ui2.rect(0, 0, 400, 260))
	assert quicklook_tree_has_preview_image(view)
	free_tree(view)
	mut cache := VinixPreviewCache{}
	mut canvas := new_scaled_canvas(6, 4, 6, 4, 1)
	defer {
		cache.clear()
		unsafe { free(canvas.pixels) }
	}
	canvas.clear(0x123456)
	assert cache.draw(mut canvas, surface_path, 1, 1, 4, 2)
	assert canvas.logical_pixel(1, 1) == 0xff0000
	assert canvas.logical_pixel(4, 2) == 0x7fff7f
	assert canvas.logical_pixel(0, 0) == 0x123456
	cached_pixels := cache.pixels
	canvas.clear(0x123456)
	canvas.clip = Clip{ x: 2, y: 1, w: 1, h: 1 }
	assert cache.draw(mut canvas, surface_path, 1, 1, 4, 2)
	assert cache.pixels == cached_pixels
	assert canvas.logical_pixel(1, 1) == 0x123456
	assert canvas.logical_pixel(2, 1) != 0x123456
	assert canvas.logical_pixel(3, 1) == 0x123456
	mut hidpi := new_scaled_canvas(6, 4, 12, 8, 2)
	defer { unsafe { free(hidpi.pixels) } }
	hidpi.clear(0x123456)
	assert cache.draw(mut hidpi, surface_path, 1, 1, 4, 2)
	assert unsafe { hidpi.pixels[2 * hidpi.stride + 2] } == 0xff0000
	assert unsafe { hidpi.pixels[3 * hidpi.stride + 3] } == 0xff0000
	assert unsafe { hidpi.pixels[5 * hidpi.stride + 9] } == 0x7fff7f
	canvas.clip = Clip{ x: 0, y: 0, w: 6, h: 4 }
	assert cache.draw(mut canvas, surface_path, 1, 1, 2, 1)
	assert cache.width == 2 && cache.height == 1
	preview.close()
	assert !os.exists(surface_path)
	preview.show(path)
	assert preview.message == '' && preview.surface_path != surface_path
	assert cache.draw(mut canvas, preview.surface_path, 1, 1, 2, 1)
	assert cache.path == preview.surface_path
	preview.close()
	unsafe { surface_path.free() }
}

fn test_files_quicklook_decodes_jpeg() {
	root := os.join_path(os.temp_dir(), 'vinix-files-quicklook-jpeg-test')
	os.rmdir_all(root) or {}
	os.mkdir_all(root) or { panic(err) }
	defer { os.rmdir_all(root) or {} }
	path := os.join_path(root, 'photo.jpg')
	// A 1x1 red JPEG. Exact channels vary slightly with JPEG rounding.
	encoded := '/9j/4AAQSkZJRgABAQAAAQABAAD/2wBDAAMCAgMCAgMDAwMEAwMEBQgFBQQEBQoHBwYIDAoMDAsKCwsNDhIQDQ4RDgsLEBYQERMUFRUVDA8XGBYUGBIUFRT/2wBDAQMEBAUEBQkFBQkUDQsNFBQUFBQUFBQUFBQUFBQUFBQUFBQUFBQUFBQUFBQUFBQUFBQUFBQUFBQUFBQUFBQUFBT/wAARCAABAAEDASIAAhEBAxEB/8QAHwAAAQUBAQEBAQEAAAAAAAAAAAECAwQFBgcICQoL/8QAtRAAAgEDAwIEAwUFBAQAAAF9AQIDAAQRBRIhMUEGE1FhByJxFDKBkaEII0KxwRVS0fAkM2JyggkKFhcYGRolJicoKSo0NTY3ODk6Q0RFRkdISUpTVFVWV1hZWmNkZWZnaGlqc3R1dnd4eXqDhIWGh4iJipKTlJWWl5iZmqKjpKWmp6ipqrKztLW2t7i5usLDxMXGx8jJytLT1NXW19jZ2uHi4+Tl5ufo6erx8vP09fb3+Pn6/8QAHwEAAwEBAQEBAQEBAQAAAAAAAAECAwQFBgcICQoL/8QAtREAAgECBAQDBAcFBAQAAQJ3AAECAxEEBSExBhJBUQdhcRMiMoEIFEKRobHBCSMzUvAVYnLRChYkNOEl8RcYGRomJygpKjU2Nzg5OkNERUZHSElKU1RVVldYWVpjZGVmZ2hpanN0dXZ3eHl6goOEhYaHiImKkpOUlZaXmJmaoqOkpaanqKmqsrO0tba3uLm6wsPExcbHyMnK0tPU1dbX2Nna4uPk5ebn6Onq8vP09fb3+Pn6/9oADAMBAAIRAxEAPwDwKiiivw8/04P/2Q=='
	os.write_file_array(path, base64.decode(encoded)) or { panic(err) }
	mut preview := FilesQuickLook{}
	preview.show(path)
	assert preview.open && preview.kind == .image && preview.message == ''
	surface := open_vinix_surface(preview.surface_path) or { panic('JPEG preview surface was not readable') }
	color := surface.pixel(0, 0)
	assert (color >> 16) & 0xff > 200
	assert (color >> 8) & 0xff < 40
	assert color & 0xff < 40
	surface.close()
	preview.close()
}

fn test_files_quicklook_only_opens_supported_regular_files() {
	assert files_quicklook_kind('IMAGE.JPG') == .image
	assert files_quicklook_kind('stereo.jps') == .image
	assert files_quicklook_kind('script.py') == .text
	assert files_quicklook_kind('archive.zip') == .document
	mut preview := FilesQuickLook{}
	preview.show('/tmp/does-not-exist.txt')
	assert preview.open && preview.message != ''
	preview.close()
	root := os.join_path(os.temp_dir(), 'vinix-files-quicklook-folder.txt')
	os.rmdir_all(root) or {}
	os.mkdir_all(root) or { panic(err) }
	defer { os.rmdir_all(root) or {} }
	preview.show(root)
	assert preview.open && preview.message != ''
	preview.close()
}

fn quicklook_tree_find(element ui2.Element, id string) ?ui2.Element {
	if element.id == id {
		return element
	}
	for child in element.children {
		if found := quicklook_tree_find(child, id) {
			return found
		}
	}
	return none
}

fn test_files_quicklook_panel_takes_the_image_proportions() {
	mut preview := FilesQuickLook{
		open:         true
		kind:         .image
		image_width:  1000
		image_height: 300
	}
	x, y, width, height := preview.panel(700, 400)
	// The image is scaled down to the window and the panel wraps it.
	assert width == 652
	assert height == (width - files_quicklook_inset * 2) * 3 / 10 + files_quicklook_title_height + files_quicklook_inset * 2
	assert x == (700 - width) / 2 && y == (400 - height) / 2
	// A tall image is limited by the window's height instead.
	preview.image_width = 1000
	preview.image_height = 1000
	_, _, tall_width, tall_height := preview.panel(700, 400)
	assert tall_height == 360
	assert tall_width == 360 - files_quicklook_title_height
	// A small image is not enlarged; the panel keeps a usable width.
	preview.image_width = 40
	preview.image_height = 30
	_, _, small_width, small_height := preview.panel(700, 400)
	assert small_width == files_quicklook_min_width
	assert small_height == 30 + files_quicklook_title_height + files_quicklook_inset * 2
	assert preview.contains(350, 200, 700, 400)
	assert !preview.contains(10, 10, 700, 400)
	// Text takes all the room the window has.
	preview.kind = .text
	_, _, text_width, text_height := preview.panel(700, 400)
	assert text_width == 652 && text_height == 360
}

fn test_files_quicklook_follows_the_selection_like_finder() {
	root := os.real_path(os.temp_dir()) + '/vinix-files-quicklook-follow-test'
	os.rmdir_all(root) or {}
	os.mkdir_all(os.join_path(root, 'sub')) or { panic(err) }
	defer { os.rmdir_all(root) or {} }
	image := base64.decode('iVBORw0KGgoAAAANSUhEUgAAAAIAAAABCAYAAAD0In+KAAAAD0lEQVR4nGP4z8DwHwgbABB5A359Y87XAAAAAElFTkSuQmCC')
	os.write_file_array(os.join_path(root, 'a.png'), image) or { panic(err) }
	os.write_file_array(os.join_path(root, 'b.png'), image) or { panic(err) }
	os.write_file(os.join_path(root, 'notes.txt'), 'hello\n') or { panic(err) }

	mut app := FilesContextApp{}
	app.files.browser.read(root.clone())
	a := quicklook_entry_index(app.files.browser.entries, 'a.png')
	b := quicklook_entry_index(app.files.browser.entries, 'b.png')
	sub := quicklook_entry_index(app.files.browser.entries, 'sub')
	notes := quicklook_entry_index(app.files.browser.entries, 'notes.txt')
	assert a >= 0 && b == a + 1 && sub >= 0 && notes >= 0
	app.handle(app.files.browser.entries[a].row_action)!
	app.key_input(' ')
	assert app.preview.open && app.preview.kind == .image
	assert app.preview.path == os.join_path(root, 'a.png')

	// The panel floats over the browser, which stays in the tree beneath it.
	view := app.build(ui2.rect(0, 0, 700, 400))!
	panel := quicklook_tree_find(view, files_quicklook_panel_id) or { panic('no Quick Look panel') }
	assert panel.clickable && panel.frame.width < 700
	assert quicklook_tree_has_preview_image(panel)
	assert quicklook_tree_has_action(panel, files_quicklook_close)
	assert quicklook_tree_has_action(panel, files_quicklook_open)
	assert quicklook_tree_has_action(view, app.files.browser.entries[b].row_action)
	free_tree(view)

	// Down moves the selection and the panel follows it.
	app.key_input('\x1b[B')
	assert app.files.browser.selected_row == b
	assert app.preview.open && app.preview.path == os.join_path(root, 'b.png')
	// Left and Right step through the items while the panel is open.
	app.key_input('\x1b[D')
	assert app.preview.open && app.preview.path == os.join_path(root, 'a.png')

	// A folder keeps the panel open with its icon, name and kind.
	for _ in 0 .. a - sub {
		app.key_input('\x1b[A')
	}
	assert app.files.browser.selected_row == sub
	assert app.preview.open && app.preview.kind == .generic && app.preview.is_directory
	assert app.preview.detail == tr('files.kind.folder') + ' · 0 items'
	folder_view := app.build(ui2.rect(0, 0, 700, 400))!
	folder_panel := quicklook_tree_find(folder_view, files_quicklook_panel_id) or { panic('no folder panel') }
	assert !quicklook_tree_has_action(folder_panel, files_quicklook_open)
	free_tree(folder_view)

	// Clicking another item previews it; clicking the panel itself does nothing.
	app.handle(app.files.browser.entries[notes].row_action)!
	assert app.preview.open && app.preview.kind == .text && app.preview.lines == ['hello']
	app.handle(files_quicklook_panel_id)!
	assert app.preview.open

	// Open hands the image to Preview and closes the panel.
	app.handle(app.files.browser.entries[a].row_action)!
	assert app.preview.kind == .image
	app.handle(files_quicklook_open)!
	assert !app.preview.open
	assert app.document_request.contains(files_quicklook_image_app)

	// Any other control closes the panel and then acts.
	app.key_input(' ')
	assert app.preview.open
	app.handle(files_action_view_columns)!
	assert !app.preview.open && app.files.view_mode == .columns

	app.close_app()
	app.files.free_miller_columns()
	app.files.browser.free_entries()
	unsafe {
		app.files.browser.path.free()
		app.context_path.free()
		app.document_request.free()
	}
}
