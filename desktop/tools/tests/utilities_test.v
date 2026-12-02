// Copyright (c) 2026 Alexander Medvednikov. All rights reserved.
// Use of this source code is governed by a GPL v2 license
// that can be found in the LICENSE file.

// SPDX-License-Identifier: GPL-2.0-or-later
module main

import os
import ui2

fn test_terminal_rebuild_message_reports_elapsed_after_relaunch() {
	assert terminal_rebuild_message('42 1000.00\n', 42, 1_001_890) ==
		'vinix-desktop has been rebuilt in 1.89 seconds\r\n'
	assert terminal_rebuild_message('42 1000.00\n', 43, 1_001_890) == ''
	assert terminal_rebuild_message('42 1000.00\n', 42, 999_990) == ''
	assert terminal_rebuild_message('42 1000.00\n', 42, 1_600_010) == ''
	assert terminal_rebuild_message('42 invalid\n', 42, 1_001_890) == ''
}

fn utility_tree_has_text(element ui2.Element, text string) bool {
	if element.text == text {
		return true
	}
	for child in element.children {
		if utility_tree_has_text(child, text) {
			return true
		}
	}
	return false
}

fn utility_element_named(element ui2.Element, id string) ?ui2.Element {
	if element.id == id {
		return element
	}
	for child in element.children {
		found := utility_element_named(child, id) or { continue }
		return found
	}
	return none
}

fn utility_button_with_text(element ui2.Element, text string) ?ui2.Element {
	if element.kind == .button && element.text == text {
		return element
	}
	for child in element.children {
		found := utility_button_with_text(child, text) or { continue }
		return found
	}
	return none
}

fn test_qoi_icon_decoder_preserves_rgba_and_run_pixels() {
	// A two-pixel QOI: one RGBA opcode followed by a one-pixel run. This keeps
	// the tiny asset decoder's most important alpha and run-length paths covered
	// without making the test depend on host-installed desktop artwork.
	encoded := [u8(`q`), `o`, `i`, `f`, 0, 0, 0, 2, 0, 0, 0, 1, 4, 0, 0xff, 0x12, 0x34, 0x56, 0x78,
		0xc0, 0, 0, 0, 0, 0, 0, 0, 1]
	icon := decode_qoi(encoded) or {
		assert false
		return
	}
	assert icon.width == 2
	assert icon.height == 1
	assert icon.pixels == [u32(0x78123456), 0x78123456]
}

fn test_qoi_icon_decoder_uses_all_64_index_slots() {
	// RGBA(3, 0, 0, 255) hashes to slot 62. Decode it once as a literal and
	// once through QOI_OP_INDEX so a shortened colour index cannot regress.
	encoded := [u8(`q`), `o`, `i`, `f`, 0, 0, 0, 2, 0, 0, 0, 1, 4, 0, 0xff, 3, 0, 0, 0xff, u8(62),
		0, 0, 0, 0, 0, 0, 0, 1]
	icon := decode_qoi(encoded) or {
		assert false
		return
	}
	assert icon.width == 2
	assert icon.height == 1
	assert icon.pixels == [u32(0xff030000), 0xff030000]
}

fn test_vinix_start_glyph_uses_the_wordmark_v_polygon() {
	// These coordinates are inside the left arm, the open notch and the right
	// arm of the V in vinix-logo.svg. Keeping this assertion on the shared
	// polygon prevents the Start mark from quietly becoming a generic stroked V.
	assert vinix_v_contains(11.0, 12.0)
	assert !vinix_v_contains(26.3, 12.0)
	assert vinix_v_contains(41.0, 12.0)

	mut canvas := new_canvas(48, 48)
	defer {
		unsafe { free(canvas.pixels) }
	}
	canvas.clear(0x000000)
	canvas.draw_vinix_v(0, 0, 48, 48, 0xffffff)
	assert unsafe { canvas.pixels[24 * canvas.stride + 24] } == 0xffffff
}

fn test_controller_glyphs_keep_controller_shapes_colour_and_clear_surroundings() {
	background := u32(0x141b28)
	colour := u32(0x54b1ff)
	for scale in [1, 2]! {
		for size in [16, 34]! {
			mut desktop := Desktop{ canvas: new_scaled_canvas(56, 56, 56 * scale, 56 * scale, scale) }
			defer { unsafe { free(desktop.canvas.pixels) } }
			mut hashes := [8]u32{}
			for index, name in ['ps_cross', 'ps_circle', 'ps_square', 'ps_triangle',
				'ps_select', 'ps_start', 'ps_pause', 'ps_reset']! {
				desktop.canvas.clear(background)
				assert desktop.draw_controller_glyph(name, 9, 11, size, size, colour)
				mut painted := 0
				mut solid := 0
				mut hash := u32(2166136261)
				for y in 0 .. 56 * scale {
					for x in 0 .. 56 * scale {
						pixel := unsafe { desktop.canvas.pixels[y * desktop.canvas.stride + x] }
						if x < 9 * scale || x >= (9 + size) * scale || y < 11 * scale
							|| y >= (11 + size) * scale {
							assert pixel == background
						} else if pixel != background {
							painted++
							if pixel == colour { solid++ }
						}
						hash = (hash ^ pixel) * 16777619
					}
				}
				assert painted > 8 * scale * scale
				// Small circular outlines can cover only fractions of pixels;
				// a larger or denser icon must reach the requested colour.
				if size > 16 || scale > 1 { assert solid > 0 }
				// All eight symbols must stay distinguishable at toolbar size;
				// a missing glyph or shared fallback cannot pass this check.
				for previous in 0 .. index { assert hashes[previous] != hash }
				hashes[index] = hash
				center := unsafe { desktop.canvas.pixels[(11 + size / 2) * scale * desktop.canvas.stride +
					(9 + size / 2) * scale] }
				if name in ['ps_circle', 'ps_square', 'ps_triangle', 'ps_pause', 'ps_reset'] {
					assert center == background
				} else {
					assert center == colour
				}
			}
		}
	}
}

fn test_controller_glyphs_obey_physical_clipping_and_leave_unknown_names_untouched() {
	mut desktop := Desktop{ canvas: new_scaled_canvas(40, 40, 80, 80, 2) }
	defer { unsafe { free(desktop.canvas.pixels) } }
	desktop.canvas.clear(0x102030)
	desktop.canvas.clip = Clip{ x: 17, y: 13, w: 4, h: 10 }
	assert desktop.draw_controller_glyph('ps_cross', 8, 8, 24, 24, 0xf2a5cd)
	mut painted := 0
	for y in 0 .. 80 {
		for x in 0 .. 80 {
			pixel := unsafe { desktop.canvas.pixels[y * desktop.canvas.stride + x] }
			if x < 34 || x >= 42 || y < 26 || y >= 46 {
				assert pixel == 0x102030
			} else if pixel != 0x102030 { painted++ }
		}
	}
	assert painted > 0
	desktop.canvas.clear(0x102030)
	assert !desktop.draw_controller_glyph('ps_unknown', 8, 8, 24, 24, 0xffffff)
	assert desktop.draw_controller_glyph('ps_circle', 8, 8, 0, 24, 0xffffff)
	for index in 0 .. 80 * 80 {
		assert unsafe { desktop.canvas.pixels[index] } == 0x102030
	}
}

fn test_n64_c_symbols_keep_direction_colour_and_clear_surroundings() {
	background := u32(0x141b28)
	colour := u32(0x42380d)
	for scale in [1, 2]! {
		for size in [16, 24]! {
			mut desktop := Desktop{ canvas: new_scaled_canvas(40, 40, 40 * scale, 40 * scale, scale) }
			defer { unsafe { free(desktop.canvas.pixels) } }
			mut hashes := [4]u32{}
			for index, name in ['n64_c_up', 'n64_c_down', 'n64_c_left', 'n64_c_right']! {
				desktop.canvas.clear(background)
				assert desktop.draw_n64_controller_glyph(name, 8, 8, size, size, colour)
				mut painted := 0
				mut hash := u32(2166136261)
				for y in 0 .. 40 * scale {
					for x in 0 .. 40 * scale {
						pixel := unsafe { desktop.canvas.pixels[y * desktop.canvas.stride + x] }
						if x < 8 * scale || x >= (8 + size) * scale || y < 8 * scale
							|| y >= (8 + size) * scale { assert pixel == background }
						if pixel != background { painted++ }
						hash = (hash ^ pixel) * 16777619
					}
				}
				assert painted > 10 * scale * scale
				assert unsafe { desktop.canvas.pixels[(8 + size / 2) * scale * desktop.canvas.stride +
					(8 + size / 2) * scale] } == colour
				for previous in 0 .. index { assert hashes[previous] != hash }
				hashes[index] = hash
			}
		}
	}
}

fn test_n64_body_keeps_three_grips_open_notches_and_physical_clip() {
	// Both notches make this polygon concave. Every subpixel row must fit
	// its six fixed intersections, including curve extrema and empty rows.
	for row in -20 * 128 .. 244 * 128 {
		mut intersections := [6]f64{}
		count := n64_shell_intersections(f64(row) / 128, mut intersections)
		assert count <= 6 && count % 2 == 0
		for index in 1 .. count { assert intersections[index] >= intersections[index - 1] }
	}
	background := u32(0x141b28)
	for scale in [1, 2]! {
		mut desktop := Desktop{ canvas: new_scaled_canvas(376, 242, 376 * scale, 242 * scale, scale) }
		defer { unsafe { free(desktop.canvas.pixels) } }
		desktop.canvas.clear(background)
		assert desktop.draw_n64_controller_glyph('n64_body', 8, 9, 360, 224, 0xa2aab4)
		// Each grip survives scaling, with both hand openings transparent.
		for x in [30, 180, 330]! {
			assert unsafe { desktop.canvas.pixels[(9 + 184) * scale * desktop.canvas.stride +
				(8 + x) * scale] } != background
		}
		for x in [100, 260]! {
			assert unsafe { desktop.canvas.pixels[(9 + 175) * scale * desktop.canvas.stride +
				(8 + x) * scale] } == background
		}
		assert unsafe { desktop.canvas.pixels[(9 + 219) * scale * desktop.canvas.stride +
			(8 + 180) * scale] } != background
		assert unsafe { desktop.canvas.pixels[(9 + 129) * scale * desktop.canvas.stride +
			(8 + 180) * scale] } == 0x636d79
		for y in 0 .. 242 * scale {
			for x in 0 .. 376 * scale {
				if x < 8 * scale || x >= 368 * scale || y < 9 * scale || y >= 233 * scale {
					assert unsafe { desktop.canvas.pixels[y * desktop.canvas.stride + x] } == background
				}
			}
		}
		desktop.canvas.clear(background)
		desktop.canvas.clip = Clip{ x: 180, y: 120, w: 8, h: 20 }
		assert desktop.draw_n64_controller_glyph('n64_body', 8, 9, 360, 224, 0xa2aab4)
		assert desktop.draw_n64_controller_glyph('n64_stick', 168, 114, 32, 32, 0xcfd3d8)
		mut painted := 0
		for y in 0 .. 242 * scale {
			for x in 0 .. 376 * scale {
				pixel := unsafe { desktop.canvas.pixels[y * desktop.canvas.stride + x] }
				if x < 180 * scale || x >= 188 * scale || y < 120 * scale || y >= 140 * scale {
					assert pixel == background
				} else if pixel != background { painted++ }
			}
		}
		assert painted > 0
		desktop.canvas.clear(background)
		assert !desktop.draw_n64_controller_glyph('n64_unknown', 8, 9, 360, 224, 0xffffff)
		assert desktop.draw_n64_controller_glyph('n64_body', 8, 9, 0, 224, 0xffffff)
		assert desktop.draw_n64_controller_glyph('n64_stick', 8, 9, 24, 0, 0xffffff)
		for index in 0 .. desktop.canvas.stride * desktop.canvas.physical_height {
			assert unsafe { desktop.canvas.pixels[index] } == background
		}
	}
}

fn test_wallpaper_copy_respects_canvas_clip() {
	mut canvas := new_canvas(4, 3)
	defer {
		unsafe { free(canvas.pixels) }
	}
	canvas.clear(0x010203)
	wallpaper := [u32(0x100000), 0x100001, 0x100002, 0x100003, 0x100004, 0x100005,
		0x100006, 0x100007, 0x100008, 0x100009, 0x10000a, 0x10000b]
	canvas.clip = Clip{
		x: 1
		y: 1
		w: 2
		h: 1
	}
	canvas.copy_logical_pixels(wallpaper)
	assert unsafe { canvas.pixels[0] } == 0x010203
	assert unsafe { canvas.pixels[1 * canvas.stride + 1] } == 0x100005
	assert unsafe { canvas.pixels[1 * canvas.stride + 2] } == 0x100006
	assert unsafe { canvas.pixels[1 * canvas.stride + 3] } == 0x010203
}

fn surface_test_put_u32(mut bytes []u8, offset int, value u32) {
	bytes[offset] = u8(value)
	bytes[offset + 1] = u8(value >> 8)
	bytes[offset + 2] = u8(value >> 16)
	bytes[offset + 3] = u8(value >> 24)
}

fn test_native_vinix_surface_validates_claims_and_draws_active_buffer() {
	path := os.join_path(os.temp_dir(), 'vinix-native-surface-test.bin')
	defer { os.rm(path) or {} }
	// A two-by-one surface has eight bytes in each pixel plane.
	mut bytes := []u8{len: 48 + 16, init: 0}
	surface_test_put_u32(mut bytes, 0, vinix_surface_magic)
	surface_test_put_u32(mut bytes, 4, vinix_surface_version)
	surface_test_put_u32(mut bytes, 8, u32(vinix_surface_header_size))
	surface_test_put_u32(mut bytes, 12, 2)
	surface_test_put_u32(mut bytes, 16, 1)
	surface_test_put_u32(mut bytes, 20, 8)
	surface_test_put_u32(mut bytes, 24, vinix_surface_format_xrgb8888)
	surface_test_put_u32(mut bytes, 28, 1)
	surface_test_put_u32(mut bytes, 32, ~u32(0))
	surface_test_put_u32(mut bytes, 40, 8)
	// Only buffer one is active: red then green in little-endian XRGB8888.
	bytes[56] = 0x00
	bytes[57] = 0x00
	bytes[58] = 0xff
	bytes[60] = 0x00
	bytes[61] = 0xff
	bytes[62] = 0x00
	os.write_file_array(path, bytes) or { assert false }

	surface := open_vinix_surface(path) or {
		assert false
		return
	}
	assert surface.width == 2 && surface.height == 1 && surface.stride == 8
	assert surface.pixel(0, 0) == 0xff0000
	assert surface.pixel(1, 0) == 0x00ff00
	assert vinix_surface_u32(unsafe { &u8(surface.mapping) }, 32) == 1
	surface.close()
	released := os.read_bytes(path) or {
		assert false
		return
	}
	assert vinix_surface_u32(released.data, 32) == ~u32(0)

	mut canvas := new_canvas(2, 1)
	defer {
		unsafe { free(canvas.pixels) }
	}
	canvas.clear(0)
	assert canvas.draw_vinix_surface(path, 0, 0, 2, 1)
	assert unsafe { canvas.pixels[0] } == 0xff0000
	assert unsafe { canvas.pixels[1] } == 0x00ff00
}

struct PointerFocusTestApp {}

fn (mut app PointerFocusTestApp) build(size ui2.Rect) !ui2.Element {
	return ui2.screen(0, [])
}

fn (mut app PointerFocusTestApp) handle(_ string) ! {}

fn (mut app PointerFocusTestApp) pointer_input_enabled() bool {
	return true
}

fn (mut app PointerFocusTestApp) pointer_event(_ AppPointerPhase, _ AppPointerButton, _ int, _ int, _ int, _ int, _ int) {}

struct SelectorRoutingTestApp {
mut:
	last_action string
	call_count   int
}

fn (mut app SelectorRoutingTestApp) build(_ ui2.Rect) !ui2.Element {
	return ui2.screen(0, [])
}

fn (mut app SelectorRoutingTestApp) handle(action string) ! {
	if app.last_action.len > 0 {
		unsafe { app.last_action.free() }
	}
	app.last_action = action.clone()
	app.call_count++
}

fn test_text_editor_inserts_and_navigates() {
	mut editor := TextEditorApp{
		visible_rows: 4
	}
	editor.key_input('hello\nworld')
	assert editor_bytes_text(editor.text) == 'hello\nworld'
	assert editor.cursor == editor.text.len

	// Up preserves the column, insertion happens at the cursor, then Home and
	// Delete edit in place rather than reducing the editor to an append box.
	editor.key_input('\x1b[A!')
	assert editor_bytes_text(editor.text) == 'hello!\nworld'
	assert editor.cursor == 6
	editor.key_input('\x1b[H\x1b[C\x1b[3~')
	assert editor_bytes_text(editor.text) == 'hllo!\nworld'
	assert editor.modified

	editor.key_input('\x0e')
	assert editor.pending_action == .new_document
	assert editor_bytes_text(editor.text) == 'hllo!\nworld'
	assert editor.modified
	editor.handle(editor_action_discard)!
	editor.handle(editor_action_confirm_discard)!
	assert editor.text.len == 0
	assert editor_bytes_text(editor.path) == editor_default_path
	assert !editor.modified
}

fn test_text_editor_saves_and_opens_a_real_file() {
	path := os.join_path(os.temp_dir(), 'vinix-desktop-editor-test.txt')
	mut writer := TextEditorApp{}
	writer.set_path(path)
	writer.key_input('Vinix utilities\nwork.')
	writer.save_document()
	assert !writer.modified
	assert editor_bytes_text(writer.status).starts_with('Saved ')

	mut reader := TextEditorApp{}
	reader.set_path(path)
	reader.open_document()
	assert editor_bytes_text(reader.text) == 'Vinix utilities\nwork.'
	assert reader.cursor == reader.text.len
	assert !reader.modified
	os.rm(path) or {}
}

fn test_calendar_arithmetic_and_navigation() {
	assert calendar_is_leap_year(2000)
	assert !calendar_is_leap_year(1900)
	assert calendar_days_in_month(2024, 2) == 29
	assert calendar_days_in_month(2025, 2) == 28
	assert calendar_weekday(1970, 1, 1) == 4
	assert calendar_weekday(2026, 9, 7) == 1

	mut calendar := CalendarApp{
		year: 2024
		month: 1
		selected_day: 31
	}
	calendar.refresh_labels()
	calendar.change_month(1)
	assert calendar.year == 2024
	assert calendar.month == 2
	assert calendar.selected_day == 29
	calendar.change_month(-2)
	assert calendar.year == 2023
	assert calendar.month == 12
}

fn test_clock_stopwatch_format_and_elapsed_time() {
	assert clock_stopwatch_text(0) == '00:00:00.0'
	assert clock_stopwatch_text(3_726_599) == '01:02:06.5'
	clock := ClockApp{
		running: true
		started_ms: 1_000
		accumulated_ms: 250
	}
	assert clock.elapsed(2_500) == 1_750
}

fn test_capture_png_encoder_writes_standard_truecolour_image() {
	mut canvas := new_canvas(2, 2)
	defer {
		unsafe { free(canvas.pixels) }
	}
	unsafe {
		canvas.pixels[0] = 0xff0000
		canvas.pixels[1] = 0x00ff00
		canvas.pixels[2] = 0x0000ff
		canvas.pixels[3] = 0xffffff
	}
	bytes := capture_png_bytes(&canvas)!
	defer {
		unsafe { bytes.free() }
	}
	assert bytes[..8] == [u8(0x89), `P`, `N`, `G`, `\r`, `\n`, 0x1a, `\n`]
	assert bytes[12..16].bytestr() == 'IHDR'
	assert bytes[16..20] == [u8(0), 0, 0, 2]
	assert bytes[20..24] == [u8(0), 0, 0, 2]
	assert bytes[24] == 8
	assert bytes[25] == 2
	assert bytes[bytes.len - 8..bytes.len - 4].bytestr() == 'IEND'
	icon := decode_png(bytes) or {
		assert false
		return
	}
	assert icon.width == 2
	assert icon.height == 2
	assert icon.pixels == [u32(0xffff0000), 0xff00ff00, 0xff0000ff, 0xffffffff]
	assert png_paeth(10, 20, 15) == 15
}

fn test_capture_avi_writer_indexes_every_video_frame() {
	path := os.join_path(os.temp_dir(), 'vinix-capture-test.avi')
	defer {
		os.rm(path) or {}
	}
	mut canvas := new_canvas(4, 2)
	defer {
		unsafe { free(canvas.pixels) }
	}
	canvas.clear(0x3264c8)
	mut writer := capture_open_avi(path, &canvas, 10)!
	total_offset := writer.total_frames_offset
	stream_offset := writer.stream_length_offset
	assert writer.add_frame(&canvas)
	canvas.clear(0xc86432)
	assert writer.add_frame(&canvas)
	assert writer.frames == 2
	assert writer.finish()
	bytes := os.read_bytes(path)!
	defer {
		unsafe { bytes.free() }
	}
	assert bytes[..4].bytestr() == 'RIFF'
	assert bytes[8..12].bytestr() == 'AVI '
	assert bytes[total_offset..total_offset + 4] == [u8(2), 0, 0, 0]
	assert bytes[stream_offset..stream_offset + 4] == [u8(2), 0, 0, 0]
	assert bytes[bytes.len - 40..bytes.len - 36].bytestr() == 'idx1'
}

fn test_capture_ui_issues_compositor_requests() {
	mut desktop := Desktop{}
	mut app := CaptureApp{
		desktop: &desktop
	}
	app.handle(capture_action_delay_5)!
	app.handle(capture_action_take_screenshot)!
	assert desktop.capture.request.command == .screenshot
	assert desktop.capture.request.delay == 5
	assert desktop.capture.request.sequence == 1
	app.handle(capture_action_video_tab)!
	app.handle(capture_action_fps_5)!
	app.handle(capture_action_start_video)!
	assert app.page == .video
	assert desktop.capture.request.command == .start_video
	assert desktop.capture.request.fps == 5
	assert desktop.capture.request.sequence == 2
	begin_frame_elements()
	tree := app.build(ui2.rect(0, 0, 560, 396))!
	assert utility_tree_has_text(tree, 'Record the desktop')
	assert utility_tree_has_text(tree, 'Smooth  10 fps')
	free_tree(tree)
}

fn test_native_calculator_matches_the_example_layout_and_actions() {
	mut calculator := new_calculator_app()
	defer { calculator.close_app() }
	begin_frame_elements()
	tree := calculator.build(ui2.rect(0, 0, window_width, window_height))!
	panel := utility_element_named(tree, 'calculator') or { panic('missing calculator panel') }
	display := utility_element_named(tree, 'display') or {
		panic('missing calculator display')
	}
	clear := utility_button_with_text(tree, 'C') or { panic('missing clear key') }
	equals := utility_button_with_text(tree, '=') or { panic('missing equals key') }
	assert panel.children.len == 21
	assert display.text == '0'
	assert clear.text == 'C'
	assert clear.action_id == 'C'
	assert clear.box.bg == 0xef4444
	assert clear.native_style
	assert equals.text == '='
	assert equals.action_id == '='
	assert equals.box.bg == 0x3478d4
	assert equals.text_style.bold
	two := utility_button_with_text(tree, '2') or { panic('missing 2 key') }
	plus := utility_button_with_text(tree, '+') or { panic('missing + key') }
	three := utility_button_with_text(tree, '3') or { panic('missing 3 key') }

	// 2 + 3 = 5, routed through the action ids `$vml` put in the tree.
	calculator.handle(two.action_id)!
	calculator.handle(plus.action_id)!
	calculator.handle(three.action_id)!
	calculator.handle(equals.action_id)!
	assert calculator.calculator.display == '5'
	free_tree(tree)
	updated := calculator.build(ui2.rect(0, 0, window_width, window_height))!
	updated_display := utility_element_named(updated, 'display') or {
		panic('missing updated calculator display')
	}
	assert updated_display.text == '5'
	free_tree(updated)

	// The application-process request loop resets the pool before every build.
	// Repeated interaction must not grow it while each compile-time VML tree is
	// released with its frame.
	begin_frame_elements()
	warm := calculator.build(ui2.rect(0, 0, window_width, window_height))!
	free_tree(warm)
	mut warmed_slots := 0
	for bucket in 0 .. frame_element_pool_buckets {
		warmed_slots += frame_element_pool.slots[bucket].len
	}
	for _ in 0 .. 100 {
		begin_frame_elements()
		frame := calculator.build(ui2.rect(0, 0, window_width, window_height))!
		free_tree(frame)
	}
	mut final_slots := 0
	for bucket in 0 .. frame_element_pool_buckets {
		final_slots += frame_element_pool.slots[bucket].len
	}
	assert final_slots == warmed_slots
}

fn test_terminal_sends_every_keystroke_through_the_pty_master() {
	mut input_pipe := [2]i32{}
	assert C.pipe(&input_pipe[0]) == 0
	mut terminal := TerminalApp{
		terminal: int(input_pipe[1])
	}

	// There is no private prompt state or local line buffering: type-ahead and
	// control characters belong to the tty line discipline. Backspace is
	// normalized to the default VERASE byte.
	terminal.key_input('ab\b\n\x03')
	mut sent := []u8{len: 8}
	count := C.read(input_pipe[0], sent.data, sent.len)
	assert count == 5
	assert sent[..count] == [u8(`a`), `b`, 0x7f, `\n`, 0x03]
	assert terminal.lines.len == 0

	C.close(input_pipe[0])
	C.close(input_pipe[1])
}

fn test_terminal_starts_zsh_by_default() {
	assert terminal_shell == '/bin/zsh'
}

fn test_terminal_renders_pty_echo_and_carriage_return_updates() {
	mut terminal := TerminalApp{}
	terminal.set_geometry(4, 40)
	terminal.ingest_output('progress 10%\rprogress 20%\r\n\$ '.bytes())
	assert terminal.row_string(0) == 'progress 20%'
	assert terminal.row_string(1) == '\$'
	assert terminal.rendered_row(1) == '\$ _'

	// Canonical erase echo is backspace-space-backspace. Interpret it as cursor
	// movement and overwrite, just as a terminal display does.
	terminal.ingest_output('abc\b \bD'.bytes())
	assert terminal.row_string(1) == '\$ abD'

	// BusyBox's line editor emits clear-to-end under TERM=linux, and an
	// escape sequence may straddle two non-blocking reads.
	terminal.ingest_output('\x1b['.bytes())
	terminal.ingest_output('J'.bytes())
	assert terminal.row_string(1) == '\$ abD'
}

fn test_terminal_handles_vim_alternate_screen_and_cursor_addressing() {
	mut terminal := TerminalApp{}
	terminal.set_geometry(6, 30)
	terminal.ingest_output('vinix# vim notes.txt'.bytes())

	// This is the core of a TERM=linux Vim redraw: enter the alternate screen,
	// erase it, position rows independently, set a scroll region, and finally
	// leave the alternate screen. Split one CSI sequence at a read boundary too.
	terminal.ingest_output('\x1b[?1049h\x1b[2J\x1b[Hhello\x1b[2;1Hworld'.bytes())
	terminal.ingest_output('\x1b[3;'.bytes())
	terminal.ingest_output('1H~\x1b[6;1H"notes.txt" 2L, 12B\x1b[1;6H'.bytes())
	assert terminal.alternate_screen
	assert terminal.row_string(0) == 'hello'
	assert terminal.row_string(1) == 'world'
	assert terminal.row_string(2) == '~'
	assert terminal.row_string(5) == '"notes.txt" 2L, 12B'
	assert terminal.cursor_row == 0
	assert terminal.cursor_column == 5

	// Vim uses line/character edits for economical redraws instead of repainting
	// the entire file after every keystroke.
	terminal.ingest_output('\x1b[2;1H\x1b[2@OK\x1b[1P\x1b[3X'.bytes())
	assert terminal.row_string(1) == 'OK   d'
	terminal.ingest_output('\x1b[2;5r\x1b[2;1H\x1b[Linserted'.bytes())
	assert terminal.row_string(1) == 'inserted'
	assert terminal.row_string(2) == 'OK   d'

	terminal.ingest_output('\x1b[?1049l'.bytes())
	assert !terminal.alternate_screen
	assert terminal.row_string(0) == 'vinix# vim notes.txt'
}

fn test_terminal_answers_cursor_status_queries() {
	mut replies := [2]i32{}
	assert C.pipe(&replies[0]) == 0
	mut terminal := TerminalApp{
		terminal: int(replies[1])
	}
	terminal.set_geometry(5, 20)
	// Linux cursor-shape controls end in `c` too, but are not device-attribute
	// queries and must not inject replies into Vim's keyboard input.
	terminal.ingest_output('\x1b[?1c\x1b[?8c\x1b[4;7H\x1b[6n'.bytes())
	mut answer := [32]u8{}
	count := C.read(replies[0], &answer[0], answer.len)
	assert count == 6
	assert unsafe { tos(&answer[0], int(count)) } == '\x1b[4;7R'
	C.close(replies[0])
	C.close(replies[1])
}

fn test_terminal_consumes_linux_palette_controls_without_swallowing_text() {
	mut terminal := TerminalApp{}
	terminal.set_geometry(2, 20)
	// Linux's OSC P and OSC R controls deliberately have no BEL/ST terminator.
	terminal.ingest_output('\x1b]P1ffffffX\x1b]RY'.bytes())
	assert terminal.row_string(0) == 'XY'
}

fn test_terminal_row_cache_survives_a_window_resize() {
	mut terminal := TerminalApp{}
	terminal.set_geometry(4, 20)
	terminal.ingest_output('first\r\nsecond\r\n'.bytes())
	for row in 0 .. terminal.rows {
		terminal.rendered_row(row)
	}

	// Maximising the window rebuilds the grid, which releases the cached rows.
	// Freeing an array of strings frees every string in it, so releasing the
	// rows by hand first handed the same pointers to the allocator twice and
	// aborted the terminal process.
	terminal.set_geometry(40, 120)
	assert terminal.rendered_rows.len == 40
	assert terminal.dirty_rows.len == 40
	assert terminal.rendered_row(0) == 'first'
	assert terminal.rendered_row(1) == 'second'

	terminal.set_geometry(4, 20)
	assert terminal.rendered_rows.len == 4
	assert terminal.rendered_row(0) == 'first'
	assert terminal.rendered_row(1) == 'second'
}

fn terminal_screen_contains(terminal &TerminalApp, wanted string) bool {
	for row in 0 .. terminal.rows {
		if terminal.row_string(row).contains(wanted) {
			return true
		}
	}
	return false
}

fn test_terminal_can_edit_a_file_with_vim_over_its_real_pty() {
	vim_path := '/usr/bin/vim'
	if !os.exists(vim_path) {
		return
	}
	path := os.join_path(os.temp_dir(), 'vinix-terminal-vim-test.txt')
	os.rm(path) or {}
	defer { os.rm(path) or {} }

	mut terminal := TerminalApp{
		read_buf: []u8{len: terminal_read_chunk}
	}
	terminal.set_geometry(12, 60)
	terminal.start_shell(12, 60, 480, 192)
	assert terminal.terminal >= 0
	defer { terminal.close_app() }
	terminal.key_input('${vim_path} -Nu NONE -n -i NONE ${path}\n')
	for _ in 0 .. 200 {
		terminal.poll()
		if terminal_screen_contains(&terminal, '[New]') {
			break
		}
		desktop_sleep_ms(10)
	}
	assert terminal_screen_contains(&terminal, '[New]')

	terminal.key_input('iEdited inside Vinix\x1b:wq\n')
	for _ in 0 .. 300 {
		terminal.poll()
		if os.exists(path) {
			break
		}
		desktop_sleep_ms(10)
	}
	assert os.read_file(path)! == 'Edited inside Vinix\n'
}

fn test_available_utility_applications_and_shortcut_layouts() {
	assert available_apps.len >= 49
	assert available_apps[31].process_name == 'vinix-preview'
	assert available_apps[31].keyboard && available_apps[31].pointer
	assert available_apps[32].process_name == 'vinix-console'
	assert available_apps[32].keyboard && available_apps[32].polling
	assert available_apps[32].poll_interval_ms == 1000
	assert available_apps[33].process_name == 'vinix-system-information'
	assert available_apps[33].keyboard && available_apps[33].pointer
	assert available_apps[34].process_name == 'vinix-archive'
	assert available_apps[34].keyboard && available_apps[34].polling
	assert available_apps[34].poll_interval_ms == 16
	assert available_apps[35].process_name == 'vinix-disk-utility'
	assert available_apps[35].keyboard && available_apps[35].pointer
	assert available_apps[36].process_name == 'vinix-backup'
	assert available_apps[36].keyboard && available_apps[36].polling
	assert available_apps[37].process_name == 'vinix-notes'
	assert available_apps[37].keyboard && available_apps[37].pointer && available_apps[37].polling
	assert available_apps[38].process_name == 'vinix-reminders'
	assert available_apps[38].keyboard && available_apps[38].polling
	assert available_apps[39].process_name == 'vinix-grapher'
	assert available_apps[39].keyboard && available_apps[39].polling
	assert available_apps[40].process_name == 'vinix-color-meter'
	assert available_apps[40].keyboard && available_apps[40].polling && available_apps[40].desktop_services
	assert available_apps[40].poll_interval_ms == 100
	assert available_apps[41].process_name == 'vinix-dictionary'
	assert available_apps[41].keyboard && !available_apps[41].polling
	assert available_apps[42].process_name == 'vinix-ios-ppsspp'
	assert available_apps[42].standalone && available_apps[42].pointer && available_apps[42].polling
	assert available_apps[43].title == 'PlayStation'
	assert available_apps[43].process_name == 'vinix-ps1'
	assert available_apps[43].standalone && available_apps[43].keyboard && available_apps[43].pointer
	assert available_apps[43].polling && available_apps[43].poll_interval_ms == 16
	assert available_apps[44].title == 'PlayStation 2'
	assert available_apps[44].process_name == 'vinix-ps2'
	assert available_apps[44].standalone && available_apps[44].keyboard && available_apps[44].pointer
	assert available_apps[44].polling && available_apps[44].poll_interval_ms == 16
	assert available_apps[44].width == 800 && available_apps[44].height == 680 + default_title_height
	assert app_matches(available_apps[44].title, 'playstation 2')
	assert !app_matches(available_apps[43].title, 'playstation 2')
	assert available_apps[45].title == 'Nintendo 64'
	assert available_apps[45].process_name == 'vinix-n64'
	assert available_apps[45].standalone && available_apps[45].keyboard && available_apps[45].pointer
	assert available_apps[45].polling && available_apps[45].poll_interval_ms == 16
	assert available_apps[45].width == 800 && available_apps[45].height == 680 + default_title_height
	assert available_apps[48].title == 'Emacs'
	assert available_apps[48].process_name == 'vinix-emacs'
	assert available_apps[48].keyboard && available_apps[48].pointer && available_apps[48].polling
	assert app_matches(available_apps[45].title, 'nintendo 64')
	assert !app_matches(available_apps[44].title, 'nintendo 64')
	assert available_apps[0].process_name == 'vinix-files'
	assert available_apps[0].icon == 'asset:files'
	assert available_apps[1].title == 'Firefox'
	assert available_apps[1].exclusive_command == ''
	assert available_apps[1].process_name == 'vinix-firefox'
	assert available_apps[1].icon == 'asset:firefox'
	assert available_apps[1].width == firefox_window_width
	assert available_apps[1].height == firefox_window_height + default_title_height
	assert available_apps[1].polling && available_apps[1].poll_interval_ms == 50
	assert available_apps[1].keyboard && available_apps[1].pointer
	assert available_apps[2].icon == 'asset:calculator'
	assert available_apps[2].keyboard
	assert available_apps[3].process_name == 'vinix-terminal'
	assert available_apps[3].icon == 'asset:terminal'
	assert available_apps[3].keyboard && available_apps[3].polling
	assert available_apps[4].icon == 'asset:settings'
	assert available_apps[5].title == 'Activity Monitor'
	assert available_apps[5].process_name == 'vinix-activity'
	assert available_apps[5].icon == 'asset:activity'
	assert available_apps[6].icon == 'asset:editor'
	assert available_apps[7].icon == 'asset:calendar'
	assert available_apps[7].keyboard
	assert available_apps[8].icon == 'asset:clock'
	assert available_apps[8].keyboard
	assert available_apps[9].title == 'Minecraft'
	assert available_apps[9].process_name == 'vinix-minecraft'
	assert available_apps[9].icon == 'asset:minecraft'
	assert available_apps[9].exclusive_command == ''
	assert available_apps[9].width == 1976
	assert available_apps[9].height == 1113 + default_title_height
	assert available_apps[9].keyboard && available_apps[9].polling
	assert available_apps[9].pointer
	assert available_apps[10].title == 'Wine Calculator'
	assert available_apps[10].process_name == 'vinix-wine-calculator'
	assert available_apps[10].keyboard && available_apps[10].polling
	assert available_apps[10].pointer
	assert available_apps[11].title == 'Wine Notepad'
	assert available_apps[11].process_name == 'vinix-wine-notepad'
	assert available_apps[11].keyboard && available_apps[11].polling
	assert available_apps[11].pointer
	assert available_apps[12].title == 'Microsoft Word 2013'
	assert available_apps[12].process_name == 'vinix-wine-word2013'
	assert available_apps[12].keyboard && available_apps[12].polling
	assert available_apps[12].pointer
	assert available_apps[13].title == 'Blender'
	assert available_apps[13].process_name == 'vinix-blender'
	assert available_apps[13].icon == 'asset:blender'
	assert available_apps[13].width == blender_window_width
	assert available_apps[13].height == blender_window_height + default_title_height
	assert available_apps[14].title == capture_app_title
	assert available_apps[14].process_name == 'vinix-capture'
	assert available_apps[14].icon == 'asset:capture'
	assert available_apps[14].polling
	assert available_apps[14].keyboard
	assert available_apps[13].keyboard && available_apps[13].polling
	assert available_apps[13].pointer
	assert available_apps[15].title == 'OBS Studio'
	assert available_apps[15].process_name == 'vinix-obs'
	assert available_apps[15].keyboard && available_apps[15].pointer
	assert available_apps[15].polling
	assert available_apps[16].title == 'GIMP'
	assert available_apps[16].process_name == 'vinix-gimp'
	assert available_apps[16].width == gimp_window_width
	assert available_apps[16].height == gimp_window_height + default_title_height
	assert available_apps[16].keyboard && available_apps[16].pointer
	assert available_apps[16].polling && available_apps[16].poll_interval_ms == 50
	assert available_apps[17].title == 'Disk Usage'
	assert available_apps[17].process_name == 'vinix-disk-usage'
	assert available_apps[17].icon == 'asset:disk_usage'
	assert available_apps[17].polling && available_apps[17].poll_interval_ms == 33
	assert available_apps[17].keyboard && !available_apps[17].pointer
	assert available_apps[18].title == 'VOffice Writer'
	assert available_apps[18].process_name == 'voffice-writer'
	assert available_apps[18].standalone && available_apps[18].keyboard
	assert available_apps[18].pointer && available_apps[18].polling
	assert available_apps[18].install_package == 'voffice'
	assert available_apps[19].title == 'VOffice Calc'
	assert available_apps[19].process_name == 'voffice-calc'
	assert available_apps[19].standalone && available_apps[19].keyboard
	assert available_apps[19].pointer && available_apps[19].polling
	assert available_apps[19].install_package == 'voffice'
	assert available_apps[21].title == 'Chromium'
	assert available_apps[21].process_name == 'vinix-chromium'
	assert available_apps[21].icon == 'asset:chromium'
	assert available_apps[21].width == chromium_window_width
	assert available_apps[21].height == chromium_window_height + default_title_height
	assert available_apps[21].keyboard && available_apps[21].pointer
	assert available_apps[21].polling && available_apps[21].poll_interval_ms == 50
	assert available_apps[22].title == 'DOOM'
	assert available_apps[22].process_name == 'vinix-doom'
	assert available_apps[22].icon == 'asset:doom'
	assert available_apps[22].keyboard && available_apps[22].pointer
	assert available_apps[23].title == 'Vinix in QEMU'
	assert available_apps[23].process_name == 'vinix-qemu-window'
	assert available_apps[24].title == 'Steam'
	assert available_apps[24].process_name == 'vinix-steam'
	assert available_apps[24].icon == 'asset:steam'
	assert available_apps[24].keyboard && available_apps[24].pointer
	assert available_apps[24].polling
	assert available_apps[25].title == 'Gothic II'
	assert available_apps[25].process_name == 'vinix-opengothic'
	assert available_apps[25].icon == 'builtin:gamepad'
	assert available_apps[25].width == gothic_window_width
	assert available_apps[25].height == gothic_window_height + default_title_height
	assert available_apps[25].keyboard && available_apps[25].pointer
	assert available_apps[25].polling && available_apps[25].us_keys
	assert available_apps[26].title == 'Android Calculator'
	assert available_apps[26].process_name == 'vinix-android-calculator'
	assert available_apps[26].width == android_surface_width
	assert available_apps[26].height == android_surface_height + default_title_height
	assert available_apps[26].keyboard && available_apps[26].pointer
	assert available_apps[26].polling
	assert available_apps[27].title == 'Roblox'
	assert available_apps[27].process_name == 'vinix-roblox'
	assert available_apps[27].width == roblox_surface_width
	assert available_apps[27].height == roblox_surface_height + default_title_height
	assert available_apps[27].keyboard && available_apps[27].pointer
	assert available_apps[27].polling && available_apps[27].us_keys
	assert available_apps[28].title == 'Dota 2'
	assert available_apps[28].process_name == 'vinix-dota2'
	assert available_apps[28].icon == 'builtin:gamepad'
	assert available_apps[28].width == dota2_surface_width
	assert available_apps[28].height == dota2_surface_height + default_title_height
	assert available_apps[28].keyboard && available_apps[28].pointer
	assert available_apps[28].polling && available_apps[28].poll_interval_ms == 50
	assert available_apps[28].hide_body_cursor && available_apps[28].us_keys
	assert app_start_actions.len == available_apps.len
	assert app_start_jump_actions.len == available_apps.len
	assert app_shortcut_actions.len == available_apps.len
	assert taskbar_pin_actions.len == available_apps.len
	assert (Desktop{ canvas: Canvas{ height: 720 } }).shortcut_rows() == 7
	assert (Desktop{ canvas: Canvas{ height: 600 } }).shortcut_rows() == 6
}

fn test_dota2_search_and_taskbar_pin_preserve_app_identity() {
	home := os.join_path(os.temp_dir(), 'vinix-dota2-pin-test-${os.getpid()}')
	os.mkdir_all(home) or { panic(err) }
	defer { os.rmdir_all(home) or {} }
	mut desktop := Desktop{
		canvas: Canvas{
			width: 1280
			height: 720
		}
	}
	assert desktop.pin_taskbar_app_in(home, 28)
	assert load_taskbar_pins(home) == [28]
	entries := desktop.taskbar_entries()
	assert entries.len == 1
	assert entries[0].id == 'taskpin.28'
	assert entries[0].label == 'Dota 2'
	unsafe { entries.free() }
	desktop.toggle_start_menu()
	desktop.start_menu_key_input('dota')
	root := desktop.build_tree()
	dota := utility_element_named(root, 'start.launch.28') or { panic('missing Dota search result') }
	assert dota.text == 'Dota 2'
	assert utility_element_named(root, 'start.launch.27') == none
	free_tree(root)
	desktop.close_start_menu()
	assert desktop.unpin_taskbar_app_in(home, 28)
	assert load_taskbar_pins(home).len == 0
}

fn test_roblox_apk_paths_survive_app_exec() {
	keys := ['VINIX_ROBLOX_APK', 'VINIX_ROBLOX_SPLIT_APKS']
	had_values := keys.map(C.getenv(&char(it.str)) != unsafe { nil })
	previous := keys.map(os.getenv(it))
	defer {
		for i, key in keys {
			if had_values[i] {
				os.setenv(key, previous[i], true)
			} else {
				os.unsetenv(key)
			}
		}
	}
	work := '/tmp/vinix-roblox-env-${C.getpid()}'
	os.mkdir_all(work) or { panic(err) }
	defer { os.rmdir_all(work) or {} }
	result := '${work}/result'
	fixture := '${work}/child'
	os.write_file(fixture, '#!/bin/sh\nprintf "%s\\n%s" "\$VINIX_ROBLOX_APK" "\$VINIX_ROBLOX_SPLIT_APKS" > "${result}"\n') or {
		panic(err)
	}
	os.chmod(fixture, 0o755) or { panic(err) }
	apk := '/tmp/Roblox APKs/base.apk'
	splits := '/tmp/Roblox APKs/config.arm64_v8a.apk:/tmp/Roblox APKs/config.en.apk'
	assert os.setenv(keys[0], apk, true) == 0
	assert os.setenv(keys[1], splits, true) == 0
	for name in ['vinix-roblox', 'vinix-firefox'] {
		process := desktop_spawn_app(fixture, name, 0, 'en', true, '', 0) or {
			panic('cannot execute environment fixture')
		}
		desktop_close(process.to_child)
		desktop_close(process.from_child)
		assert desktop_wait_child(process.pid) == 0
		captured := os.read_file(result) or { panic(err) }
		expected := if name == 'vinix-roblox' { '${apk}\n${splits}' } else { '\n' }
		assert captured == expected
	}
	for key in keys {
		assert os.setenv(key, '', true) == 0
		entry := desktop_roblox_environment(true, key)
		assert entry == ''
		unsafe { entry.free() }
	}
}

fn test_pointer_wire_records_have_fixed_cross_compiler_layouts() {
	// The kernel is built with the established compiler while the desktop uses
	// v3, whose `int` has a different width. These records cross into kernel and
	// C code and must therefore retain their explicit ABI sizes.
	assert sizeof(PointerPacket) == 36
	assert sizeof(AppPointerPayload) == 28
	assert sizeof(WineHostEvent) == 20
	assert int(WineHostEventKind.wheel_down) == 10
	assert sizeof(VinixInputEvent) == 24
}

fn test_native_surface_input_preserves_buttons_and_scroll() {
	mut input_pipe := [2]i32{}
	assert C.pipe(&input_pipe[0]) == 0
	mut app := NativeSurfaceApp{
		input_fd: int(input_pipe[1])
		surface_width: 100
		surface_height: 50
		ready: true
	}

	app.pointer_event(.down, .right, 0, 100, 100, 200, 200)
	app.pointer_event(.scroll, .no_button, -2, 100, 100, 200, 200)
	mut records := [2]VinixInputEvent{}
	assert C.read(input_pipe[0], &records[0], sizeof(VinixInputEvent) * 2) == sizeof(VinixInputEvent) * 2
	assert records[0].kind == u32(VinixInputEventKind.button_down)
	assert records[0].value == int(AppPointerButton.right)
	assert records[0].x == 50 && records[0].y == 25
	assert records[1].kind == u32(VinixInputEventKind.wheel)
	assert records[1].value == -2

	C.close(input_pipe[0])
	C.close(input_pipe[1])
}

fn test_hosted_x11_input_forwards_context_menu_and_wheel() {
	mut input_pipe := [2]i32{}
	assert C.pipe(&input_pipe[0]) == 0
	mut app := HostedX11App{
		input_fd: int(input_pipe[1])
		surface_width: 100
		surface_height: 50
		ready: true
	}

	app.pointer_event(.down, .right, 0, 100, 100, 200, 200)
	app.pointer_event(.scroll, .no_button, -2, 100, 100, 200, 200)
	mut records := [3]WineHostEvent{}
	assert C.read(input_pipe[0], &records[0], sizeof(WineHostEvent) * 3) == sizeof(WineHostEvent) * 3
	assert records[0].kind == u32(WineHostEventKind.right_down)
	assert records[0].x == 50 && records[0].y == 25
	assert records[1].kind == u32(WineHostEventKind.wheel_down)
	assert records[2].kind == u32(WineHostEventKind.wheel_down)

	C.close(input_pipe[0])
	C.close(input_pipe[1])
}

fn test_xwd_bilinear_filter_preserves_edges_and_blends_the_middle() {
	assert xwd_bilinear_color(0x123456, 0xffffff, 0xffffff, 0xffffff, 0, 0) == 0x123456
	assert xwd_bilinear_color(0x000000, 0xffffff, 0xffffff, 0xffffff, 128, 0) == 0x808080
	assert xwd_bilinear_color(0xff0000, 0x00ff00, 0x0000ff, 0xffffff, 128, 128) == 0x808080
}

fn test_office_xwd_repairs_only_transparent_ui_pixels() {
	assert office2013_is_artifact_pixel(0x000000)
	assert office2013_is_artifact_pixel(0x3c3c3c)
	assert office2013_is_artifact_pixel(0x2d2d2d)
	assert !office2013_is_artifact_pixel(0x3d3d3d)
	assert !office2013_is_artifact_pixel(0x003c3c)
	assert office2013_has_transparent_backing(140, 35)
	assert office2013_presented_color(0x000000, 122, 26) == 0xffffff
	assert office2013_presented_color(0x2d2d2d, 140, 35) == 0xffffff
	assert office2013_presented_color(0x161616, 140, 35) == 0xffffff
	assert office2013_presented_color(0x3c3c3c, 140, 35) == 0xffffff
	assert office2013_presented_color(0x16406a, 140, 35) == 0xffffff
	assert office2013_presented_color(0x000000, 100, 35) == 0x000000
	assert office2013_presented_color(0x000000, 100, 62) == 0xffffff
	assert office2013_presented_color(0x000000, 100, 70) == 0x000000
	assert office2013_presented_color(0x000000, 160, 70) == 0xffffff
	assert office2013_presented_color(0x000000, 500, 70) == 0x000000
	assert office2013_presented_color(0x000000, 567, 70) == 0xffffff
	assert office2013_presented_color(0x000000, 600, 56) == 0xffffff
	assert office2013_presented_color(0x000000, 640, 70) == 0xffffff
	assert office2013_presented_color(0x000000, 600, 145) == 0x000000
}

fn test_office_ribbon_repaints_every_damaged_tab_with_native_text() {
	mut desktop := Desktop{
		canvas: new_canvas(wine_word2013_surface_width, wine_word2013_surface_height)
		fonts: load_fonts()
	}
	desktop.canvas.fill_rect(0, 0, desktop.canvas.width, desktop.canvas.height, 0xffffff)
	desktop.draw_office2013_tab_labels(0, 0, desktop.canvas.width, desktop.canvas.height)
	for index, center in office2013_tab_centers {
		left := if index == 0 {
			122
		} else {
			(office2013_tab_centers[index - 1] + center) / 2
		}
		right := if index + 1 == office2013_tab_centers.len {
			660
		} else {
			(center + office2013_tab_centers[index + 1]) / 2
		}
		mut ink := 0
		for y in office2013_tab_top .. office2013_tab_top + office2013_tab_height {
			for x in left .. right {
				if unsafe { desktop.canvas.pixels[y * desktop.canvas.stride + x] } != 0xffffff {
					ink++
				}
			}
		}
		assert ink > 10
	}
	assert unsafe { desktop.canvas.pixels[26 * desktop.canvas.stride + 157] } == 0xffffff
	unsafe { free(voidptr(desktop.canvas.pixels)) }
}

fn test_start_button_opens_a_windows_7_style_menu_and_searches_programs() {
	mut desktop := Desktop{
		canvas: Canvas{
			width: 1024
			height: 768
		}
	}

	root := desktop.build_tree()
	start := utility_element_named(root, action_start_toggle) or { panic('missing Start button') }
	assert start.text == ''
	assert start.image_path == 'builtin:vinix'
	assert int(start.frame.x) == desktop.taskbar_padding()
	assert int(start.frame.width) == start_button_width
	assert !utility_tree_has_text(root, 'New window')
	free_tree(root)

	desktop.toggle_start_menu()
	assert desktop.start_menu_open
	menu := desktop.build_tree()
	panel := utility_element_named(menu, action_start_panel) or { panic('missing Start menu') }
	assert panel.clickable
	assert int(panel.frame.x) == desktop.taskbar_padding()
	assert int(panel.frame.y + panel.frame.height) == 768 - taskbar_height
	assert utility_tree_has_text(menu, 'All Programs  >')
	assert utility_tree_has_text(menu, 'Shut down')
	free_tree(menu)

	desktop.handle_start_action(action_start_all)
	assert desktop.start_menu_all_apps
	all_programs := desktop.build_tree()
	assert utility_tree_has_text(all_programs, '<  Back')
	assert utility_tree_has_text(all_programs, tr('start.next_page'))
	free_tree(all_programs)
	mut word_found := false
	for _ in 0 .. available_apps.len {
		desktop.handle_start_action(action_start_next)
		page := desktop.build_tree()
		word_found = utility_tree_has_text(page, 'Microsoft Word 2013')
		free_tree(page)
		if word_found { break }
	}
	assert word_found

	desktop.start_menu_key_input('note')
	assert desktop.start_menu_query.bytestr() == 'note'
	assert !desktop.start_menu_all_apps
	results := desktop.build_tree()
	programs := utility_element_named(results, 'start.programs') or {
		panic('missing Start program pane')
	}
	assert utility_tree_has_text(programs, 'Wine Notepad')
	assert !utility_tree_has_text(programs, 'Calculator')
	free_tree(results)

	desktop.start_menu_key_input('\x7f')
	assert desktop.start_menu_query.bytestr() == 'not'
	desktop.start_menu_key_input('\x1b')
	assert !desktop.start_menu_open
	assert desktop.start_menu_query.len == 0
	assert start_menu_matches('Activity Monitor', 'MON')
	assert !start_menu_matches('Terminal', 'file')
}

fn test_start_menu_system_link_opens_system_window() {
	mut desktop := Desktop{
		canvas: Canvas{
			width: 1024
			height: 768
		}
	}
	desktop.toggle_start_menu()
	desktop.handle_start_action(action_start_system)
	assert !desktop.start_menu_open
	assert desktop.windows.len == 1
	assert desktop.windows[0].title == 'System'
	assert desktop.windows[0].page == .system
}

fn test_taskbar_keeps_a_bottom_right_clock_and_open_windows() {
	mut desktop := Desktop{
		canvas: Canvas{
			width: 1280
			height: 720
		}
	}
	desktop.spawn('One', .welcome, 10, 10, 300, 200)
	desktop.spawn('Two', .system, 20, 20, 300, 200)
	desktop.update_taskbar_clock_at(0)

	root := desktop.build_tree()
	taskbar := utility_element_named(root, 'taskbar') or { panic('missing taskbar') }
	assert int(taskbar.frame.height) == 32
	assert int(taskbar.frame.y + taskbar.frame.height) == desktop.canvas.height
	assert utility_element_named(taskbar, action_window_overview) == none
	assert utility_element_named(taskbar, action_show_desktop) != none
	assert utility_element_named(taskbar, 'tray.icon.network') != none
	assert utility_element_named(taskbar, action_tray_overflow) != none
	assert utility_element_named(taskbar, action_start_toggle) != none
	assert utility_element_named(taskbar, 'task.1') != none
	assert utility_element_named(taskbar, 'task.2') != none
	clock_time := utility_element_named(taskbar, 'clock.time') or { panic('missing taskbar clock') }
	assert utility_element_named(taskbar, 'clock.date') == none
	assert utility_element_named(taskbar, 'build.time') == none
	assert utility_element_named(taskbar, 'build.date') == none
	build_stamp := utility_element_named(root, 'desktop.build') or { panic('missing wallpaper build stamp') }
	build_time := utility_element_named(build_stamp, 'build.time') or { panic('missing desktop build time') }
	build_date := utility_element_named(build_stamp, 'build.date') or { panic('missing desktop build date') }
	assert build_time.text.starts_with('Built ')
	assert build_date.text.len > 0
	assert build_stamp.frame.x == shortcut_left
	assert build_stamp.frame.y == wallpaper_build_top
	assert build_time.text_style.align == .left
	assert build_date.text_style.align == .left
	assert clock_time.text == '00:00:00'
	assert desktop.tooltip_text(action_taskbar_clock) == 'Thu 1 Jan'
	assert utility_element_named(taskbar, action_taskbar_clock) != none
	assert int(clock_time.frame.x + clock_time.frame.width) == 1280 - taskbar_show_desktop_width - desktop.taskbar_gap()
	free_tree(root)

	desktop.close_window(2)
	desktop.close_window(1)
	empty := desktop.build_tree()
	empty_taskbar := utility_element_named(empty, 'taskbar') or { panic('missing empty taskbar') }
	assert utility_element_named(empty_taskbar, 'task.1') == none
	assert utility_element_named(empty_taskbar, 'task.2') == none
	assert utility_element_named(empty_taskbar, action_start_toggle) != none
	assert utility_element_named(empty_taskbar, 'clock.time') != none
	free_tree(empty)
}

fn test_switching_to_macos_preserves_the_default_taskbar() {
	width := 1280
	height := 720
	mut desktop := Desktop{
		canvas: new_scaled_canvas(width, height, width, height, 1)
		fonts: load_fonts()
		settings: Settings{
			taskbar_show_overview: true
			taskbar_show_workspaces: true
			keyboard_layouts: 3
		}
	}
	defer {
		unsafe { free(desktop.canvas.pixels) }
	}
	first := desktop.spawn('Example', .welcome, 10, 10, 300, 200)
	desktop.windows[0].icon = 'builtin:folder'
	desktop.update_taskbar_clock_at(0)
	desktop.set_hover(action_tray_input)

	top := height - taskbar_height
	mut default_pixels := []u32{len: width * taskbar_height}
	default_root := desktop.build_tree()
	desktop.render(default_root)
	for i in 0 .. default_pixels.len {
		default_pixels[i] = unsafe { desktop.canvas.pixels[width * top + i] }
	}
	free_tree(default_root)

	desktop.settings.theme = .macos
	root := desktop.build_tree()
	taskbar := utility_element_named(root, 'taskbar') or { panic('missing macOS taskbar') }
	assert int(taskbar.frame.x) == 0
	assert int(taskbar.frame.y) == top
	assert int(taskbar.frame.width) == width
	assert int(taskbar.frame.height) == taskbar_height
	entry := utility_element_named(taskbar, 'task.${first}') or { panic('missing task button') }
	assert entry.text == 'Example'
	assert entry.image_path == 'builtin:folder'
	assert utility_element_named(taskbar, action_taskbar_clock) != none
	desktop.render(root)
	for i in 0 .. default_pixels.len {
		assert unsafe { desktop.canvas.pixels[width * top + i] } == default_pixels[i]
	}
	free_tree(root)
}

fn test_open_calendar_task_button_shows_local_today() {
	mut desktop := Desktop{
		canvas:   Canvas{
			width:  1280
			height: 720
		}
		settings: Settings{
			theme: .windows7
		}
	}
	id := desktop.spawn('Calendar', .welcome, 0, 0, 300, 200)
	desktop.windows[0].icon = 'asset:calendar'
	desktop.update_taskbar_clock_at(0)
	root := desktop.build_tree()
	entry := utility_element_named(root, 'task.${id}') or { panic('missing Calendar task button') }
	assert entry.image_path == 'builtin:calendar_today'
	free_tree(root)

	mut icon_desktop := Desktop{
		canvas:            new_scaled_canvas(48, 40, 48, 40, 1)
		fonts:             load_fonts()
		tz_offset_seconds: 3 * 3600
	}
	defer {
		unsafe { free(icon_desktop.canvas.pixels) }
	}
	// 21:00 UTC is midnight in the desktop's +03:00 local time. The
	// weekday and the number both need to change without reopening Calendar.
	icon_desktop.update_taskbar_clock_at(0)
	icon_desktop.canvas.clear(0x5d84ab)
	icon_desktop.draw_calendar_today_icon(0, 0, 48, 40)
	mut before := []u32{len: 48 * 40}
	for pixel in 0 .. before.len {
		before[pixel] = unsafe { icon_desktop.canvas.pixels[pixel] }
	}
	icon_desktop.update_taskbar_clock_at(21 * 3600)
	icon_desktop.canvas.clear(0x5d84ab)
	icon_desktop.draw_calendar_today_icon(0, 0, 48, 40)
	mut weekday_changed := false
	mut day_changed := false
	for y in 4 .. 35 {
		for x in 8 .. 40 {
			at := y * 48 + x
			if before[at] != unsafe { icon_desktop.canvas.pixels[at] } {
				if y < 15 {
					weekday_changed = true
				} else if y >= 19 {
					day_changed = true
				}
			}
		}
	}
	assert weekday_changed
	assert day_changed
}

fn test_clicking_a_taskbar_window_button_focuses_without_minimizing() {
	mut desktop := Desktop{
		canvas: Canvas{
			width: 800
			height: 600
		}
	}
	first := desktop.spawn('One', .welcome, 10, 10, 300, 200)
	second := desktop.spawn('Two', .system, 20, 20, 300, 200)
	assert desktop.focus == second
	desktop.targets << HitTarget{
		action_id: 'task.${first}'
		x: 60
		y: 560
		width: 150
		height: 30
	}

	desktop.on_pointer_down(80, 575)
	assert desktop.focus == first
	assert desktop.windows.last().id == first
	assert !desktop.windows.last().minimized

	// Re-clicking the selected taskbar button keeps the window focused instead
	// of hiding it; minimize remains an explicit title-bar action.
	desktop.on_pointer_down(80, 575)
	assert desktop.focus == first
	assert !desktop.windows.last().minimized
}

fn test_hover_owns_action_past_source_lifetime() {
	mut desktop := Desktop{}
	mut source := 'win.2.close'.clone()
	source_pointer := source.str

	desktop.set_hover(source)
	assert desktop.hover == 'win.2.close'
	assert desktop.hover.str != source_pointer

	unsafe { source.free() }
	assert desktop.hover == 'win.2.close'
	desktop.set_hover('')
	assert desktop.hover == ''
}

fn test_hit_target_owns_remote_action_past_tree_lifetime() {
	mut desktop := Desktop{}
	action := editor_action_document.clone()
	source_pointer := action.str
	element := ui2.Element{
		kind:      .view
		id:        action
		key:       remote_owned_element_key
		clickable: true
		enabled:   true
	}

	desktop.record_target(&element, 10, 20, 100, 80)
	assert desktop.targets.len == 1
	assert desktop.targets[0].owns_action
	assert desktop.targets[0].world == .application
	assert desktop.targets[0].action_id.str != source_pointer
	free_tree(element)

	assert desktop.hit_action(50, 50) == editor_action_document
	desktop.clear_hit_targets()
	assert desktop.targets.len == 0
}

fn test_remote_selectors_cannot_become_desktop_commands() {
	mut desktop := Desktop{
		canvas: Canvas{
			width: 800
			height: 600
		}
	}
	mut app := &SelectorRoutingTestApp{}
	desktop.apps << app
	id := desktop.spawn('App', .app, 100, 80, 400, 260)
	desktop.windows[0].app_index = 0
	for spoofed in ['win.${id}.close', action_start_toggle, 'shortcut.0',
		capture_action_take_screenshot] {
		element := ui2.Element{
			kind:      .button
			action_id: spoofed.clone()
			key:       remote_owned_element_key
			enabled:   true
		}
		desktop.record_target(&element, 130, 130, 100, 40)
		free_tree(element)
		action, world := desktop.hit_action_world(150, 150)
		assert action == spoofed
		assert world == .application
		before := app.call_count
		desktop.on_pointer_down(150, 150)
		assert app.call_count == before + 1
		assert app.last_action == spoofed
		assert desktop.windows.len == 1
		assert !desktop.windows[0].minimized
		assert desktop.capture.owner_window_id == 0
		assert !desktop.start_menu_open
		assert desktop.shortcut_press.app_index < 0
		desktop.clear_hit_targets()
	}

	titlebar := ui2.Element{
		kind:      .button
		action_id: 'win.${id}.titlebar'
		key:       remote_owned_element_key
		enabled:   true
	}
	desktop.record_target(&titlebar, 130, 130, 100, 40)
	free_tree(titlebar)
	click := desktop.titlebar_pointer_down_at(TitlebarClick{}, 150, 150, 1_000)
	assert click.window_id == 0
	assert desktop.drag.kind == .none_
	assert app.last_action == 'win.${id}.titlebar'
	desktop.clear_hit_targets()
	unsafe { app.last_action.free() }
}

fn test_capture_selector_bridge_belongs_to_capture_window() {
	mut desktop := Desktop{
		canvas: Canvas{
			width: 800
			height: 600
		}
	}
	mut app := &SelectorRoutingTestApp{}
	desktop.apps << app
	id := desktop.spawn(capture_app_title, .app, 100, 80, 400, 260)
	desktop.windows[0].app_index = 0
	element := ui2.Element{
		kind:      .button
		action_id: capture_action_take_screenshot.clone()
		key:       remote_owned_element_key
		enabled:   true
	}
	desktop.record_target(&element, 130, 130, 100, 40)
	free_tree(element)
	desktop.on_pointer_down(150, 150)
	assert app.last_action == capture_action_take_screenshot
	assert desktop.capture.owner_window_id == id
	assert desktop.windows[0].minimized
	desktop.clear_hit_targets()
	unsafe { app.last_action.free() }
}

fn test_app_selector_cannot_execute_compositor_context_menu_action() {
	mut desktop := Desktop{
		canvas: Canvas{
			width: 800
			height: 600
		}
	}
	for spoofed in [file_context_delete, create_context_panel] {
		desktop.set_create_context_menu(.files, -1, true, '', 100, 100)
		element := ui2.Element{
			kind:      .button
			action_id: spoofed.clone()
			key:       remote_owned_element_key
			enabled:   true
		}
		desktop.record_target(&element, 130, 130, 100, 40)
		free_tree(element)
		assert !desktop.create_context_left_down(150, 150)
		assert !create_context_menu.visible
		assert !create_context_menu.swallow_left_release
		desktop.clear_hit_targets()
	}
}

fn test_clock_and_build_stamp_stay_visible_at_m1_200_percent_scale() {
	// The 3024×1964 M1 framebuffer becomes a 1512×982 logical desktop. The
	// taskbar reserves a logical status area before allocating task buttons,
	// which maps back to the physical lower-right corner during presentation.
	mut desktop := Desktop{
		canvas: Canvas{
			width: desktop_scaled_extent(3024, desktop_scale_200)
			height: desktop_scaled_extent(1964, desktop_scale_200)
		}
	}
	desktop.update_taskbar_clock_at(0)
	root := desktop.build_tree()
	taskbar := utility_element_named(root, 'taskbar') or { panic('missing taskbar') }
	clock := utility_element_named(taskbar, 'clock.time') or { panic('missing taskbar clock') }
	stamp := utility_element_named(root, 'desktop.build') or { panic('missing wallpaper build stamp') }
	build_time := utility_element_named(stamp, 'build.time') or { panic('missing build time') }
	build_date := utility_element_named(stamp, 'build.date') or { panic('missing build date') }
	embedded_epoch := i64($d('vinix_build_epoch', 0))
	epoch := if embedded_epoch > 0 { embedded_epoch } else { os.file_last_mod_unix(os.executable()) }
	assert epoch > 0
	expected_time, expected_date := desktop.taskbar_build_strings_at(epoch, desktop_gpu_driver_enabled())
	assert build_time.text == expected_time
	assert build_date.text == expected_date
	first_shortcut := utility_element_named(root, app_shortcut_actions[0]) or { panic('missing Files shortcut') }
	assert stamp.frame.x == first_shortcut.frame.x
	assert stamp.frame.y + stamp.frame.height <= first_shortcut.frame.y
	clock_inset := taskbar_show_desktop_width + desktop.taskbar_gap()
	assert int(clock.frame.x + clock.frame.width) == desktop.canvas.width - clock_inset
	assert int(clock.frame.x + clock.frame.width) * desktop_scale_200 == 3024 - 2 * clock_inset
	assert int(taskbar.frame.y) * desktop_scale_200 == 1964 - 2 * taskbar_height
	free_tree(root)
	unsafe {
		expected_time.free()
		expected_date.free()
	}
}

fn test_firefox_uses_the_hosted_x11_window_path() {
	factory := available_apps[1]
	assert factory.process_name == 'vinix-firefox'
	assert factory.exclusive_command == ''
	assert factory.open != unsafe { nil }
	assert factory.polling && factory.keyboard && factory.pointer
}

fn test_gimp_uses_the_hosted_x11_window_path() {
	factory := available_apps[16]
	assert factory.process_name == 'vinix-gimp'
	assert factory.exclusive_command == ''
	assert factory.open != unsafe { nil }
	assert factory.polling && factory.keyboard && factory.pointer
}

fn test_libreoffice_uses_the_hosted_x11_window_path() {
	factory := available_apps[20]
	assert factory.title == 'LibreOffice'
	assert factory.process_name == 'vinix-libreoffice'
	assert factory.exclusive_command == ''
	assert factory.open != unsafe { nil }
	assert factory.polling && factory.keyboard && factory.pointer
	assert factory.width == libreoffice_window_width
	assert factory.height == libreoffice_window_height + default_title_height
}

fn test_chromium_uses_the_hosted_x11_window_path() {
	factory := available_apps[21]
	assert factory.process_name == 'vinix-chromium'
	assert factory.exclusive_command == ''
	assert factory.open != unsafe { nil }
	assert factory.polling && factory.keyboard && factory.pointer
}

fn test_clicking_a_hosted_surface_raises_and_focuses_its_vinix_window() {
	mut desktop := Desktop{
		canvas: Canvas{
			width: 800
			height: 600
		}
	}
	desktop.apps << PointerFocusTestApp{}
	hosted_id := desktop.spawn('Hosted', .app, 20, 20, 300, 220)
	desktop.windows[0].app_index = 0
	desktop.spawn('Other', .welcome, 400, 40, 300, 220)
	assert desktop.focus != hosted_id

	desktop.on_pointer_down(80, 100)
	assert desktop.focus == hosted_id
	assert desktop.windows.last().id == hosted_id
	assert desktop.pointer_capture == hosted_id

	desktop.on_pointer_up(80, 100)
	assert desktop.pointer_capture == 0
}

fn test_external_display_handoff_redraws_and_reports_failures() {
	mut desktop := Desktop{
		canvas: new_canvas(800, 600)
	}
	desktop.wallpaper_valid = true
	desktop.external_finished(.success)
	assert desktop.dirty
	assert !desktop.wallpaper_valid
	assert desktop.windows.len == 0

	desktop.external_finished(.unavailable)
	assert desktop.windows.len == 1
	assert desktop.windows[0].title == 'External application'
	assert desktop.windows[0].page == .external_error
	assert desktop.external_error.contains('not installed')
	assert desktop.external_error_title == 'External application could not start'

	unsafe { free(voidptr(desktop.canvas.pixels)) }
}

fn test_activity_monitor_uses_only_real_process_rows() {
	mut app := ActivityApp{}
	tree := app.build(ui2.rect(0, 0, 520, 360))!
	assert utility_tree_has_text(tree, 'MB')
	free_tree(tree)
	app.monitor.free_rows()
}

fn utility_activity_record(pid int, name string, memory u64, cpu_ns u64) ActivitySample {
	mut record := ActivitySample{
		pid:          i32(pid)
		memory_bytes: memory
		cpu_time_ns:  cpu_ns
	}
	for index := 0; index < name.len && index < activity_name_len - 1; index++ {
		record.name[index] = name[index]
	}
	return record
}

fn utility_activity_pids(app &ActivityApp) []int {
	mut pids := []int{}
	for row in app.monitor.rows {
		pids << row.pid
	}
	return pids
}

fn test_activity_monitor_sorts_by_the_clicked_heading() {
	mut app := ActivityApp{}
	mut header := ActivityTable{
		total:        3
		total_memory: 256 * 1024 * 1024
		free_memory:  192 * 1024 * 1024
		sample_ns:    1_000_000_000
	}
	mut records := [
		utility_activity_record(3, '/usr/bin/vinix-desktop[3]', 30_000_000, 0),
		utility_activity_record(7, '/usr/bin/vinix-files[7]', 13_000_000, 0),
		utility_activity_record(2, '/bin/sh[2]', 9_000_000, 0),
	]
	app.monitor.apply_snapshot(&header, unsafe { &records[0] }, records.len)
	header.sample_ns += 1_000_000_000
	records[0].cpu_time_ns += 100_000_000
	records[2].cpu_time_ns += 500_000_000
	app.monitor.apply_snapshot(&header, unsafe { &records[0] }, records.len)

	// The busiest process first, until a heading says otherwise.
	assert utility_activity_pids(&app) == [2, 3, 7]
	tree := app.build(ui2.rect(0, 0, 520, 360))!
	// The headings are the controls; the buttons that used to sort are gone.
	assert !utility_tree_has_text(tree, 'CPU') && !utility_tree_has_text(tree, 'RAM')
	for text in ['Name', 'PID', '% CPU', 'Memory'] {
		assert utility_tree_has_text(tree, text), text
	}
	cpu := utility_element_named(tree, activity_action_cpu) or { panic('missing CPU heading') }
	assert cpu.tooltip == 'Sort by CPU'
	assert cpu.accessibility_value == 'descending'
	pid := utility_element_named(tree, activity_action_pid) or { panic('missing PID heading') }
	assert pid.tooltip == 'Sort by PID'
	assert pid.accessibility_value == ''
	free_tree(tree)

	// A second click on the heading in use turns the list round.
	app.handle(activity_action_cpu)!
	assert utility_activity_pids(&app) == [7, 3, 2]
	// A new column sorts the way it is read: pids and names from the start,
	// memory from the largest.
	app.handle(activity_action_pid)!
	assert utility_activity_pids(&app) == [2, 3, 7]
	app.handle(activity_action_pid)!
	assert utility_activity_pids(&app) == [7, 3, 2]
	app.handle(activity_action_memory)!
	assert utility_activity_pids(&app) == [3, 7, 2]
	app.handle(activity_action_name)!
	assert utility_activity_pids(&app) == [7, 2, 3]
	app.handle(activity_action_name)!
	assert utility_activity_pids(&app) == [3, 2, 7]
	reversed := app.build(ui2.rect(0, 0, 520, 360))!
	name := utility_element_named(reversed, activity_action_name) or { panic('missing Name heading') }
	assert name.accessibility_value == 'descending'
	free_tree(reversed)

	// The next sample keeps the order that was chosen.
	header.sample_ns += 1_000_000_000
	app.monitor.apply_snapshot(&header, unsafe { &records[0] }, records.len)
	assert utility_activity_pids(&app) == [3, 2, 7]
	app.monitor.free_rows()
}

fn test_native_process_names_are_presented_as_app_names() {
	mut sample := ActivitySample{}
	name := '/usr/bin/vinix-activity[42]'
	for index := 0; index < name.len; index++ {
		sample.name[index] = name[index]
	}
	display := activity_name_of(&sample)
	assert display == 'Activity Monitor'
	unsafe { display.free() }
}

fn test_application_tree_protocol_round_trip() {
	child := ui2.Element{
		...ui2.button_with_image('save', 'Save', 'builtin:editor', ui2.rect(7, 9, 80, 24), ui2.BoxStyle{
			bg:            0x123456
			radius:        6
			border_color:  0x654321
			border_left:   1
			border_top:    2
			border_right:  3
			border_bottom: 4
		}, ui2.TextStyle{
			color:            0xfefefe
			background_color: 0x010203
			size:             13
			font_family:      'mono'
			bold:             true
			italic:           true
			underline:        true
			shadow:           true
			align:            .center
		})
		native_style: true
		checked:      true
		submit_id:    'save.submit'
		placeholder:  'Filename'
		tooltip:      'Write the document'
		emit_change:  true
		secure:       true
		padding_left: 7
		value:        42
		min_value:    2
		max_value:    82
		step:         5
		orientation:  .vertical
		padding:      9
		value_track:  true
		toggle_group: 'format'
		menu:         [ui2.MenuEntry{ id: 'one', title: 'One' }]
		slider_style: ui2.SliderStyle{
			track_color:       0x111111
			value_track_color: 0x222222
			thumb_color:       0x333333
			track_width:       3
			thumb_size:        17
		}
		switch_style: ui2.SwitchStyle{
			inactive_track_color: 0x444444
			active_track_color:   0x555555
			thumb_color:          0x666666
			disabled_track_color: 0x777777
			disabled_thumb_color: 0x888888
		}
	}
	root := ui2.screen(0xabcdef, [child])
	mut encoded := []u8{}
	encode_app_element(root, mut encoded)!
	decoded := decode_app_tree(encoded)!
	assert decoded.box.bg == 0xabcdef
	assert decoded.children.len == 1
	button := decoded.children[0]
	assert button.kind == .button
	assert button.id == 'save'
	assert button.text == 'Save'
	assert button.image_path == 'builtin:editor'
	assert button.frame.x == 7 && button.frame.y == 9
	assert button.box.bg == 0x123456 && button.box.radius == 6
	assert button.box.border_color == 0x654321 && button.box.border_bottom == 4
	assert button.text_style.font_family == 'mono'
	assert button.text_style.bold && button.text_style.italic && button.text_style.underline
	assert button.text_style.shadow
	assert button.text_style.align == .center
	assert button.native_style
	assert button.checked
	assert button.submit_id == 'save.submit'
	assert button.placeholder == 'Filename'
	assert button.tooltip == 'Write the document'
	assert button.emit_change && button.secure
	assert button.padding_left == 7
	assert button.value == 42 && button.min_value == 2 && button.max_value == 82
	assert button.step == 5 && button.orientation == .vertical && button.padding == 9
	assert button.value_track && button.toggle_group == 'format'
	assert button.menu.len == 1 && button.menu[0].title == 'One'
	assert button.slider_style.track_color == 0x111111
	assert button.slider_style.thumb_size == 17
	assert button.switch_style.active_track_color == 0x555555
	free_tree(root)
	free_tree(decoded)
	unsafe { encoded.free() }
}

// ── DiskUsage ─────────────────────────────────────────────────────────

fn disk_usage_test_tree() string {
	root := os.join_path(os.temp_dir(), 'vinix-disk-usage-test')
	os.rmdir_all(root) or {}
	os.mkdir_all(os.join_path(root, 'big', 'nested')) or { panic(err) }
	os.mkdir_all(os.join_path(root, 'small')) or { panic(err) }
	os.write_file(os.join_path(root, 'big', 'a.bin'), 'a'.repeat(4096)) or { panic(err) }
	os.write_file(os.join_path(root, 'big', 'nested', 'b.bin'), 'b'.repeat(2048)) or { panic(err) }
	original := os.join_path(root, 'small', 'c.bin')
	os.write_file(original, 'c'.repeat(512)) or { panic(err) }
	// The same 512 bytes under a second name, and a directory that is only a
	// name. Counting either one would overstate the tree.
	os.link(original, os.join_path(root, 'small', 'c-link.bin')) or { panic(err) }
	os.symlink(os.join_path(root, 'big'), os.join_path(root, 'big-link')) or { panic(err) }
	return root
}

fn disk_usage_scan_to_completion(mut app DiskUsageApp, root string) {
	app.scan(root)
	for step := 0; app.scanner.phase == .scanning && step < 1000; step++ {
		assert app.poll()
	}
	assert app.scanner.phase == .complete
}

fn test_disk_usage_walk_counts_a_real_tree_once() {
	root := disk_usage_test_tree()
	defer {
		os.rmdir_all(root) or {}
	}
	mut app := DiskUsageApp{}
	defer {
		app.close_app()
	}
	disk_usage_scan_to_completion(mut app, root)

	// Three regular files: the hard link is the same bytes under a second name
	// and the symbolic link is followed by nothing.
	assert app.scanner.files == 3
	assert app.scanner.total_bytes == 4096 + 2048 + 512
	assert app.scanner.directories == 4
	assert app.scanner.unreadable == 0

	// A folder's total is its whole subtree, so `big` outranks the nested
	// directory whose bytes it also contains.
	dirs := app.scanner.dirs_rank.entries
	assert dirs.len == 3
	assert dirs[0].name == 'big'
	assert dirs[0].bytes == 4096 + 2048
	assert dirs[1].name == 'nested'
	assert dirs[1].bytes == 2048
	assert dirs[2].name == 'small'
	assert dirs[2].bytes == 512

	files := app.scanner.files_rank.entries
	assert files.len == 3
	assert files[0].name == 'a.bin'
	assert files[0].bytes == 4096
	assert files[1].name == 'b.bin'
	assert files[1].bytes == 2048
	// Whichever of the two names readdir reported first is the one that was
	// counted; the other was recognised as the same inode and skipped.
	assert files[2].bytes == 512
	assert files[2].name in ['c.bin', 'c-link.bin']
}

fn test_disk_usage_scan_is_resumable_and_can_be_stopped() {
	root := disk_usage_test_tree()
	defer {
		os.rmdir_all(root) or {}
	}
	mut app := DiskUsageApp{}
	defer {
		app.close_app()
	}
	app.scan(root)
	assert app.scanner.phase == .scanning
	// A scan in progress is a stack of open directories, and stopping is what
	// closes them without throwing away what has been counted.
	assert app.scanner.stack.len > 0
	app.scanner.cancel()
	assert app.scanner.phase == .cancelled
	assert app.scanner.stack.len == 0
	// Nothing polls a stopped scan forward.
	assert !app.poll()

	disk_usage_scan_to_completion(mut app, root)
	assert !app.poll()
	assert app.scanner.files == 3
}

fn test_disk_usage_reports_an_unreadable_root_instead_of_failing() {
	mut app := DiskUsageApp{}
	defer {
		app.close_app()
	}
	app.scan('/vinix-disk-usage-does-not-exist')
	assert app.scanner.phase == .failed
	assert app.scanner.error == 'cannot open /vinix-disk-usage-does-not-exist'
	tree := app.build(ui2.rect(0, 0, 880, 546)) or { panic(err) }
	assert utility_tree_has_text(tree, 'UNREADABLE')
	assert utility_tree_has_text(tree, 'cannot open /vinix-disk-usage-does-not-exist')
}

fn test_disk_usage_window_ranks_folders_and_descends_into_one() {
	root := disk_usage_test_tree()
	defer {
		os.rmdir_all(root) or {}
	}
	mut app := DiskUsageApp{}
	defer {
		app.close_app()
	}
	disk_usage_scan_to_completion(mut app, root)

	tree := app.build(ui2.rect(0, 0, 880, 546)) or { panic(err) }
	assert utility_tree_has_text(tree, 'Disk Usage')
	assert utility_tree_has_text(tree, 'Largest folders')
	assert utility_tree_has_text(tree, 'Largest files')
	assert utility_tree_has_text(tree, 'COMPLETE')
	assert utility_tree_has_text(tree, '6.50 KB')
	assert utility_tree_has_text(tree, 'a.bin')
	// A completed scan's folder rows are what a pointer descends with; a
	// running one's are not, because the ranking moves underneath the click.
	assert utility_element_named(tree, 'disk_usage.dir.0') != none

	app.handle('disk_usage.dir.0') or { panic(err) }
	assert app.scanner.root == os.join_path(root, 'big')
	disk_usage_scan_to_completion(mut app, os.join_path(root, 'big'))
	assert app.scanner.files == 2
	assert app.scanner.total_bytes == 4096 + 2048

	app.handle('disk_usage.up') or { panic(err) }
	assert app.scanner.root == root
}

fn test_disk_usage_formats_sizes_counts_and_durations() {
	// The standalone program's formatter, to the digit.
	assert disk_usage_size_text(0) == '0 B'
	assert disk_usage_size_text(1023) == '1023 B'
	assert disk_usage_size_text(1024) == '1.00 KB'
	assert disk_usage_size_text(1536) == '1.50 KB'
	assert disk_usage_size_text(10 * 1024) == '10.0 KB'
	assert disk_usage_size_text(100 * 1024) == '100 KB'
	assert disk_usage_size_text(1024 * 1024) == '1.00 MB'
	assert disk_usage_size_text(u64(3) * 1024 * 1024 * 1024) == '3.00 GB'

	assert disk_usage_count_text(0) == '0'
	assert disk_usage_count_text(999) == '999'
	assert disk_usage_count_text(1000) == '1,000'
	assert disk_usage_count_text(1234567) == '1,234,567'

	assert disk_usage_duration_text(940) == '940 ms'
	assert disk_usage_duration_text(1500) == '1.5 sec'
	assert disk_usage_duration_text(65000) == '1 min 5 sec'
}

fn test_disk_usage_ranking_keeps_only_the_largest_entries() {
	mut ranking := DiskUsageRanking{}
	defer {
		ranking.release()
	}
	// More candidates than the ranking holds, offered smallest first so every
	// one of them has to displace the floor to get in.
	for index in 0 .. disk_usage_rank_limit * 2 {
		ranking.consider('name'.clone(), 'path'.clone(), u64(index + 1))
	}
	assert ranking.entries.len == disk_usage_rank_limit
	assert ranking.entries[0].bytes == u64(disk_usage_rank_limit * 2)
	assert ranking.entries[disk_usage_rank_limit - 1].bytes == u64(disk_usage_rank_limit + 1)
	assert ranking.floor == u64(disk_usage_rank_limit + 1)
	// Anything at or below the floor is rejected without disturbing the order.
	ranking.consider('name'.clone(), 'path'.clone(), 1)
	assert ranking.entries[disk_usage_rank_limit - 1].bytes == u64(disk_usage_rank_limit + 1)
}

fn test_disk_usage_identity_set_answers_each_device_and_inode_once() {
	mut seen := DiskUsageIdentitySet{}
	defer {
		seen.release()
	}
	seen.reset()
	assert seen.add(disk_usage_identity_key(1, 2))
	assert !seen.add(disk_usage_identity_key(1, 2))
	assert seen.add(disk_usage_identity_key(2, 2))
	// Past its load factor the table rehashes, and every key it already held
	// has to still be in it afterwards.
	for inode in 0 .. u64(disk_usage_identity_slots * 2) {
		seen.add(disk_usage_identity_key(9, inode))
	}
	assert !seen.add(disk_usage_identity_key(1, 2))
	assert !seen.add(disk_usage_identity_key(2, 2))
	for inode in 0 .. u64(disk_usage_identity_slots * 2) {
		assert !seen.add(disk_usage_identity_key(9, inode))
	}
}

fn test_shortcut_order_normalizes_without_changing_app_identity() {
	input := [3, 3, -1, available_apps.len + 1, 1]
	order := normalize_shortcut_order(input)
	defer { unsafe { order.free() } }
	assert order.len == available_apps.len
	assert order[0] == 3
	assert order[1] == 1
	assert shortcut_order_contains(order, 0)
}

fn test_shortcut_click_commits_only_on_release_over_same_icon() {
	mut desktop := Desktop{
		shortcut_order: default_shortcut_order()
	}
	defer { unsafe { desktop.shortcut_order.free() } }
	assert desktop.begin_shortcut_press(app_shortcut_actions[0], 10, 10)
	assert desktop.shortcut_press.app_index == 0
	launched := desktop.finish_shortcut_press_in(os.temp_dir(), app_shortcut_actions[0], 10,
		10) or { -1 }
	assert launched == 0
	assert desktop.begin_shortcut_press(app_shortcut_actions[2], 10, 10)
	if unexpected := desktop.finish_shortcut_press_in(os.temp_dir(), app_shortcut_actions[0],
		10, 10) {
		assert unexpected == -1
	}
}

fn test_shortcut_release_processes_coalesced_final_drag_position() {
	root := os.join_path(os.temp_dir(), 'vinix-shortcut-order-test')
	os.rmdir_all(root) or {}
	os.mkdir_all(root) or { panic(err) }
	defer { os.rmdir_all(root) or {} }

	mut desktop := Desktop{
		shortcut_order: default_shortcut_order()
		canvas:         new_canvas(1024, 768)
	}
	defer {
		unsafe {
			desktop.shortcut_order.free()
			free(desktop.canvas.pixels)
		}
	}
	app_index := desktop.shortcut_order[0]
	assert desktop.begin_shortcut_press(app_shortcut_actions[app_index], shortcut_left + 2,
		desktop.shortcut_grid_top() + 2)
	// pump_pointer can deliver this final movement only after setting buttons to
	// the released level. Completion must still reorder and must not treat the
	// stale original-icon hit action as a click.
	drop_x := shortcut_left + 2
	drop_y := desktop.shortcut_grid_top() + 3 * (shortcut_height + shortcut_gap) + 2
	target := desktop.shortcut_order_slot_for_visible_slot(3)
	if unexpected := desktop.finish_shortcut_press_in(root, app_shortcut_actions[app_index],
		drop_x, drop_y) {
		panic('coalesced shortcut release unexpectedly launched app ${unexpected}')
	}
	assert desktop.shortcut_slot_for_app(app_index) == target
	assert desktop.shortcut_press.app_index == -1

	loaded := load_shortcut_order(root)
	defer { unsafe { loaded.free() } }
	assert loaded == desktop.shortcut_order
}

fn test_shortcut_release_outside_an_icon_restores_preview_without_persisting() {
	root := os.join_path(os.temp_dir(), 'vinix-shortcut-invalid-drop-test')
	os.rmdir_all(root) or {}
	os.mkdir_all(root) or { panic(err) }
	defer { os.rmdir_all(root) or {} }

	mut desktop := Desktop{
		shortcut_order: default_shortcut_order()
		canvas:         new_canvas(1024, 768)
	}
	defer {
		unsafe {
			desktop.shortcut_order.free()
			free(desktop.canvas.pixels)
		}
	}
	app_index := desktop.shortcut_order[0]
	assert desktop.begin_shortcut_press(app_shortcut_actions[app_index], shortcut_left + 2,
		desktop.shortcut_grid_top() + 2)
	target := desktop.shortcut_order_slot_for_visible_slot(3)
	desktop.update_shortcut_drag(shortcut_left + 2,
		desktop.shortcut_grid_top() + 3 * (shortcut_height + shortcut_gap) + 2)
	assert desktop.shortcut_slot_for_app(app_index) == target

	if unexpected := desktop.finish_shortcut_press_in(root, '', 600, 500) {
		panic('invalid shortcut drop unexpectedly launched app ${unexpected}')
	}
	assert desktop.shortcut_slot_for_app(app_index) == 0
	assert !os.exists(shortcut_order_path(root))
}
