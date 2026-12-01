// Copyright (c) 2026 Alexander Medvednikov. All rights reserved.
// Use of this source code is governed by a GPL v2 license
// that can be found in the LICENSE file.

// SPDX-License-Identifier: GPL-2.0-or-later
@[has_globals]
module main

import time
import ui2

// The whole desktop is staged for these tests, so NativeApp and the rest come
// from the application itself rather than being restated here.
//
// Display and Battery are two categories of the desktop's one Settings
// application now. They report a device rather than changing the desktop, so
// they build and handle with no desktop behind them, which is what lets these
// tests drive them without standing a window manager up.

__global (
	fixture_state        BacklightState
	fixture_result       BacklightResult
	fixture_write_result BacklightResult
	fixture_writes       int
	fixture_percent      int
	fixture_wifi_state   WifiState
	fixture_wifi_result  WifiResult
	fixture_wifi_action  WifiResult
	fixture_wifi_radios  int
	fixture_wifi_enabled bool
	fixture_wifi_scans   int
	fixture_wifi_joins   int
	fixture_wifi_joined  WifiNetwork
	fixture_wifi_password_len int
)

fn fixture_read(mut out BacklightState) BacklightResult {
	if fixture_result == .ok {
		out = fixture_state
	}
	return fixture_result
}

fn fixture_write(percent int) BacklightResult {
	fixture_writes++
	fixture_percent = percent
	if fixture_write_result == .ok {
		fixture_state.requested_nits = backlight_percent_to_nits(&fixture_state, percent) or { panic('percent') }
		fixture_state.pending = true
	}
	return fixture_write_result
}

fn fixture_wifi_read(mut out WifiState) WifiResult {
	if fixture_wifi_result == .ok {
		out = fixture_wifi_state
	}
	return fixture_wifi_result
}

fn fixture_wifi_radio(enabled bool) WifiResult {
	fixture_wifi_radios++
	fixture_wifi_enabled = enabled
	if fixture_wifi_action == .ok {
		fixture_wifi_state.radio_on = enabled
		if !enabled {
			fixture_wifi_state.scanning = false
		}
	}
	return fixture_wifi_action
}

fn fixture_wifi_scan() WifiResult {
	fixture_wifi_scans++
	if fixture_wifi_action == .ok {
		fixture_wifi_state.scanning = true
	}
	return fixture_wifi_action
}

fn fixture_wifi_join(network &WifiNetwork, password []u8) WifiResult {
	fixture_wifi_joins++
	fixture_wifi_joined = *network
	fixture_wifi_password_len = password.len
	if fixture_wifi_action == .ok {
		fixture_wifi_state.driver_state = 4
	}
	return fixture_wifi_action
}

fn wifi_fixture_app() &SettingsApp {
	mut app := fixture_app()
	mut state := WifiState{
		driver_state: 3
		radio_on: true
		writable: true
		count: 2
	}
	state.networks[0] = WifiNetwork{ ssid_len: 4, secure: false, channel: 6, rssi: -70 }
	state.networks[1] = WifiNetwork{ ssid_len: 6, secure: true, channel: 44, rssi: -38 }
	for i, byte in 'Open'.bytes() {
		state.networks[0].ssid[i] = byte
	}
	for i, byte in 'Strong'.bytes() {
		state.networks[1].ssid[i] = byte
	}
	state.count = 7
	for index in 2 .. state.count {
		state.networks[index] = WifiNetwork{
			ssid_len: 2
			secure: index % 2 == 0
			channel: index + 1
			rssi: -80 - index
		}
		state.networks[index].ssid[0] = `N`
		state.networks[index].ssid[1] = u8(`0` + index)
	}
	fixture_wifi_state = state
	fixture_wifi_result = .ok
	fixture_wifi_action = .ok
	fixture_wifi_radios = 0
	fixture_wifi_enabled = true
	fixture_wifi_scans = 0
	fixture_wifi_joins = 0
	fixture_wifi_joined = WifiNetwork{}
	fixture_wifi_password_len = 0
	app.wifi_read = fixture_wifi_read
	app.wifi_radio = fixture_wifi_radio
	app.wifi_scan = fixture_wifi_scan
	app.wifi_join = fixture_wifi_join
	return app
}

fn fixture_app() &SettingsApp {
	fixture_state = BacklightState{
		requested_nits: 100
		actual_nits: 99
		min_nits: 2
		max_nits: 400
		online: true
		writable: true
	}
	fixture_result = .ok
	fixture_write_result = .ok
	fixture_writes = 0
	fixture_percent = -1
	desktop_configure_scale(1920, 1080)
	mut app := &SettingsApp{
		category: .display
		read_state: fixture_read
		write_percent: fixture_write
	}
	app.refresh()
	return app
}

fn element_named(root ui2.Element, id string) ?ui2.Element {
	if root.id == id {
		return root
	}
	for child in root.children {
		found := element_named(child, id) or { continue }
		return found
	}
	return none
}

fn test_settings_display_controls_and_explicit_writes() {
	mut app := fixture_app()
	root := app.build(ui2.rect(0, 0, 620, 376)) or { panic(err) }
	display_index := settings_categories.index(SettingsCategory.display)
	assert display_index >= 0
	element_named(root, '${settings_action_category}${display_index}') or {
		panic('missing Display category')
	}
	assert SettingsCategory.display.title() == 'Display'
	assert fixture_writes == 0
	app.handle('settings.refresh') or { panic(err) }
	assert fixture_writes == 0
	app.handle('settings.brightness.75') or { panic(err) }
	assert fixture_writes == 1 && fixture_percent == 75
	assert app.state.requested_nits == 301 && app.state.actual_nits == 99
	assert app.state.pending
	assert app.status_text().contains('pending')
	app.handle('settings.brightness.invalid') or { panic(err) }
	assert fixture_writes == 1
}

fn test_settings_scale_choices_and_stale_hits() {
	mut app := fixture_app()
	mut root := app.build(ui2.rect(0, 0, 620, 376)) or { panic(err) }
	scale_100 := element_named(root, settings_scale_100_action) or { panic('missing 100% scale') }
	mut scale_200 := element_named(root, settings_scale_200_action) or { panic('missing 200% scale') }
	assert scale_100.text == '100%'
	assert scale_200.text == '200%'
	assert scale_100.box.bg == control_chosen_face
	assert scale_200.box.bg == control_face

	app.handle(settings_scale_200_action) or { panic(err) }
	assert desktop_requested_scale() == desktop_scale_200
	root = app.build(ui2.rect(0, 0, 620, 376)) or { panic(err) }
	scale_200 = element_named(root, settings_scale_200_action) or { panic('missing selected 200% scale') }
	assert scale_200.box.bg == control_chosen_face

	battery_index := settings_categories.index(SettingsCategory.battery)
	assert battery_index >= 0
	app.handle('${settings_action_category}${battery_index}') or { panic(err) }
	app.handle(settings_scale_100_action) or { panic(err) }
	assert desktop_requested_scale() == desktop_scale_200
}

fn test_desktop_scale_defaults_and_extents() {
	assert desktop_default_scale(2304, 1440) == desktop_scale_200
	assert desktop_default_scale(2560, 1600) == desktop_scale_200
	assert desktop_default_scale(3024, 1964) == desktop_scale_200
	assert desktop_default_scale(1920, 1080) == desktop_scale_100
	assert desktop_default_scale(1024, 768) == desktop_scale_100
	assert desktop_scaled_extent(2560, desktop_scale_200) == 1280
	assert desktop_scaled_extent(2559, desktop_scale_200) == 1280
	assert desktop_scaled_extent(1920, desktop_scale_100) == 1920
}

fn test_200_percent_text_uses_native_resolution_glyphs() {
	initial_scale := desktop_configure_scale(240, 60)
	assert initial_scale == desktop_scale_100
	mut desktop := Desktop{
		canvas: new_scaled_canvas(240, 60, 240, 60, initial_scale)
		fonts: load_fonts()
	}
	defer {
		unsafe { free(voidptr(desktop.canvas.pixels)) }
		desktop_configure_scale(1920, 1080)
	}
	desktop_request_scale(desktop_scale_200)
	desktop.apply_requested_scale()
	assert desktop.canvas.width == 120 && desktop.canvas.height == 30
	assert desktop.canvas.physical_width == 240 && desktop.canvas.physical_height == 60
	assert desktop.canvas.scale == desktop_scale_200
	desktop.canvas.clear(0xffffff)
	face := desktop.face_for(ui2.TextStyle{
		size: 13
	})
	assert face.raster_scale == desktop_scale_200
	desktop.canvas.draw_text(face, 2, 2, 'Settings', 0x000000)

	// Enlarging a 1x mask makes both pixels in every physical pair identical.
	// A glyph rasterised at the panel resolution has independent coverage at
	// those pixels, which preserves its one-physical-pixel antialiased edge.
	mut native_edge := false
	for y := 0; y < desktop.canvas.physical_height && !native_edge; y++ {
		for x := 0; x + 1 < desktop.canvas.physical_width; x += desktop_scale_200 {
			left := unsafe { desktop.canvas.pixels[y * desktop.canvas.stride + x] }
			right := unsafe { desktop.canvas.pixels[y * desktop.canvas.stride + x + 1] }
			if left != right {
				native_edge = true
				break
			}
		}
	}
	assert native_edge
}

fn test_200_percent_traffic_lights_use_native_resolution_circles() {
	mut desktop := Desktop{
		canvas:   new_scaled_canvas(40, 20, 80, 40, desktop_scale_200)
		settings: Settings{
			theme:       .macos
			button_side: .left
		}
	}
	defer {
		unsafe { free(voidptr(desktop.canvas.pixels)) }
	}
	desktop.canvas.clear(0xffffff)
	close := desktop.title_button('window.close', 'builtin:traffic_close', theme_macos.button_inset, true, false)
	desktop.draw_button(&close, int(close.frame.x), int(close.frame.y), int(close.frame.width), int(close.frame.height))

	// A logical-pixel circle would make every aligned 2x2 physical block the
	// same colour. The native-rasterised arc has independent coverage within
	// at least one of those blocks.
	mut native_edge := false
	for y := 0; y + 1 < desktop.canvas.physical_height && !native_edge; y += 2 {
		for x := 0; x + 1 < desktop.canvas.physical_width; x += 2 {
			base := unsafe { desktop.canvas.pixels[y * desktop.canvas.stride + x] }
			right := unsafe { desktop.canvas.pixels[y * desktop.canvas.stride + x + 1] }
			below := unsafe { desktop.canvas.pixels[(y + 1) * desktop.canvas.stride + x] }
			if base != right || base != below {
				native_edge = true
				break
			}
		}
	}
	assert native_edge
}

fn test_catalina_checkbox_uses_native_hidpi_curves_and_tick() {
	mut desktop := Desktop{
		canvas:   new_scaled_canvas(40, 24, 80, 48, desktop_scale_200)
		settings: Settings{
			theme: .macos
		}
	}
	defer {
		unsafe { free(desktop.canvas.pixels) }
	}
	desktop.canvas.clear(0xffffff)
	checkbox := ui2.Element{
		kind:    .checkbox
		id:      'files'
		checked: true
		enabled: true
	}
	desktop.draw_button(&checkbox, 4, 1, 32, 22)
	desktop.draw_button(&ui2.Element{
		...checkbox
		id:      'empty'
		checked: false
	}, 22, 1, 18, 22)

	// At least one logical corner pixel contains independent physical coverage.
	// The old 1x raster repeated one value across every 2x2 block.
	physical_left := 4 * desktop_scale_200
	physical_top := 5 * desktop_scale_200
	empty_left := 22 * desktop_scale_200
	mut native_corner := false
	for py := physical_top; py < physical_top + 28 && !native_corner; py += 2 {
		for px := empty_left; px < empty_left + 28; px += 2 {
			base := unsafe { desktop.canvas.pixels[py * desktop.canvas.stride + px] }
			right := unsafe { desktop.canvas.pixels[py * desktop.canvas.stride + px + 1] }
			below := unsafe { desktop.canvas.pixels[(py + 1) * desktop.canvas.stride + px] }
			if base != right || base != below {
				native_corner = true
				break
			}
		}
	}
	assert native_corner

	// The tick has partially covered edge pixels between its white core and
	// blue face; a scaled logical DDA can produce only solid 2x2 white blocks.
	mut antialiased_tick := false
	for py := physical_top + 6; py < physical_top + 24 && !antialiased_tick; py++ {
		for px := physical_left + 6; px < physical_left + 24; px++ {
			pixel := unsafe { desktop.canvas.pixels[py * desktop.canvas.stride + px] }
			if pixel != catalina_control_accent && pixel != u32(0xffffff) {
				antialiased_tick = true
				break
			}
		}
	}
	assert antialiased_tick
}

fn test_catalina_cursor_has_complete_native_resolution_masks() {
	assert catalina_cursor_white_1x.len == catalina_cursor_height
	assert catalina_cursor_black_1x.len == catalina_cursor_height
	assert catalina_cursor_white_2x.len == catalina_cursor_height * desktop_scale_200
	assert catalina_cursor_black_2x.len == catalina_cursor_height * desktop_scale_200
	for row in catalina_cursor_white_1x {
		assert row.len == catalina_cursor_width
	}
	for row in catalina_cursor_black_1x {
		assert row.len == catalina_cursor_width
	}
	for row in catalina_cursor_white_2x {
		assert row.len == catalina_cursor_width * desktop_scale_200
	}
	for row in catalina_cursor_black_2x {
		assert row.len == catalina_cursor_width * desktop_scale_200
	}
}

fn test_catalina_cursor_uses_clean_hidpi_artwork() {
	background := u32(0x202020)
	mut desktop := Desktop{
		canvas:   new_scaled_canvas(20, 24, 40, 48, desktop_scale_200)
		settings: Settings{
			theme: .macos
		}
	}
	defer {
		unsafe { free(desktop.canvas.pixels) }
	}
	desktop.canvas.clear(background)
	desktop.draw_cursor()

	// The first two physical pixels belong to one logical pixel but have
	// independent coverage in the native 2x mask. The old enlarged 1x capture
	// repeated them and looked soft.
	unsafe {
		assert desktop.canvas.pixels[0] == background
		assert desktop.canvas.pixels[1] != background
	}
	// The final cursor column is transparent on every row. A missing entry in
	// the former flat alpha array shifted scanlines into this column, producing
	// the reported black vertical line.
	for y in 0 .. catalina_cursor_height * desktop_scale_200 {
		unsafe {
			assert desktop.canvas.pixels[y * desktop.canvas.stride + catalina_cursor_width * desktop_scale_200 - 1] == background
		}
	}
}

fn test_catalina_theme_uses_measured_window_chrome() {
	assert theme_macos.title_height == 22
	assert theme_macos.button_size == 12
	assert theme_macos.button_size + theme_macos.button_gap == 20
	assert theme_macos.button_inset == 8
	assert theme_macos.title_active_bg == 0xe4e4e4
	assert theme_macos.title_active_bg2 == 0xd1d1d1
	assert theme_macos.title_highlight == 0xf3f3f3
	assert theme_macos.title_divider == 0xababab
	assert theme_macos.title_inactive_bg == 0xf6f6f6
	assert theme_macos.title_inactive_bg2 == 0xf6f6f6
	assert theme_macos.title_inactive_highlight == 0xfbfbfb
	assert theme_macos.title_inactive_divider == 0xd1d1d1
	assert theme_macos.window_body == 0xececec
	mut gradient := new_scaled_canvas(1, 20, 1, 20, 1)
	defer {
		unsafe { free(gradient.pixels) }
	}
	gradient.vertical_gradient_inclusive(0, 0, 1, 20, theme_macos.title_active_bg, theme_macos.title_active_bg2)
	for row in 0 .. 20 {
		expected := u32(0xe4e4e4) - u32(row) * u32(0x010101)
		unsafe {
			assert gradient.pixels[row] == expected
		}
	}

	d := Desktop{
		settings: Settings{
			theme:       .macos
			button_side: .left
		}
	}
	close := d.title_button('close', 'builtin:traffic_close', theme_macos.button_inset, true, true)
	minimize := d.title_button('minimize', 'builtin:traffic_minimize', 28, true, true)
	zoom := d.title_button('zoom', 'builtin:zoom', 48, true, true)
	assert int(close.frame.x) == 8 && int(close.frame.y) == 5
	assert close.box.bg == 0xff5f57 && close.box.border_color == 0xe0463e
	assert close.box.border_left == 1 && close.box.border_top == 1
	assert close.box.border_right == 1 && close.box.border_bottom == 1
	assert close.text_style.color == 0x4d0000
	assert minimize.box.bg == 0xffbd2e && minimize.box.border_color == 0xdea123
	assert minimize.text_style.color == 0x995700
	assert zoom.box.bg == 0x28c940 && zoom.box.border_color == 0x1aab29
	assert zoom.text_style.color == 0x006500
	assert close.image_path == 'builtin:traffic_close'
	assert zoom.image_path == 'builtin:zoom'

	idle := d.title_button('idle', 'builtin:close', 8, false, false)
	assert idle.box.bg == 0xdcdcdc && idle.box.border_color == 0xd1d1d1
	assert idle.image_path == ''
}

fn test_settings_choices_request_native_catalina_buttons() {
	idle := settings_choice('settings.theme.0', 'Default', 0, 0, 120, false)
	selected := settings_choice('settings.theme.1', 'macOS', 128, 0, 120, true)
	assert idle.native_style
	assert selected.native_style
	assert !idle.checked
	assert selected.checked
	assert selected.accessibility_role == 'radio'
	assert selected.accessibility_value == 'selected'
}

fn test_remote_settings_selections_keep_their_accent_during_another_click() {
	root := ui2.screen(0xffffff, [
		settings_choice('settings.side.0', 'Right', 10, 10, 100, true),
		settings_choice('settings.side.1', 'Left', 120, 10, 100, false),
		settings_toggle('settings.keyboard.enable.0', 'English', 230, 10, 100, true),
	])
	mut encoded := []u8{}
	encode_app_element(root, mut encoded) or { panic(err) }
	decoded := decode_app_tree(encoded) or { panic(err) }
	mut desktop := Desktop{
		canvas:   new_scaled_canvas(340, 50, 340, 50, 1)
		fonts:    load_fonts()
		settings: Settings{
			theme: .macos
		}
		hover:    'settings.side.1'
	}
	defer {
		free_tree(root)
		free_tree(decoded)
		unsafe {
			encoded.free()
			free(desktop.canvas.pixels)
		}
	}
	assert decoded.children[0].accessibility_role == 'radio'
	assert decoded.children[2].accessibility_role == 'checkbox'
	for buttons in [u32(0), button_left, u32(0)] {
		desktop.buttons = buttons
		desktop.canvas.clear(theme_macos.window_body)
		for button in decoded.children {
			desktop.draw_button(&button, int(button.frame.x), 10, 100, 28)
		}
		bezel_top := 13 * desktop.canvas.stride
		other_edge := if buttons == button_left {
			catalina_button_pressed_outer[0]
		} else {
			catalina_button_normal_outer[0]
		}
		unsafe {
			assert desktop.canvas.pixels[bezel_top + 60] == catalina_button_default_outer[0]
			assert desktop.canvas.pixels[bezel_top + 170] == other_edge
			assert desktop.canvas.pixels[bezel_top + 280] == catalina_button_default_outer[0]
		}
	}
}

fn test_catalina_native_button_uses_measured_normal_default_and_pressed_renditions() {
	mut desktop := Desktop{
		canvas:   new_scaled_canvas(360, 80, 360, 80, 1)
		settings: Settings{
			theme: .macos
		}
	}
	defer {
		unsafe { free(desktop.canvas.pixels) }
	}
	desktop.canvas.clear(theme_macos.window_body)

	normal := ui2.Element{
		kind:         .button
		id:           'normal'
		frame:        ui2.rect(10, 10, 100, 28)
		native_style: true
	}
	desktop.draw_button(&normal, 10, 10, 100, 28)
	// The 21-pixel bezel is centred in the 28-pixel hit target. Its top and
	// bottom rows are the two independently measured Catalina edge colours.
	unsafe {
		assert desktop.canvas.pixels[13 * desktop.canvas.stride + 30] == catalina_button_normal_outer[0]
		assert desktop.canvas.pixels[14 * desktop.canvas.stride + 30] == catalina_button_face
		assert desktop.canvas.pixels[32 * desktop.canvas.stride + 30] == catalina_button_face
		assert desktop.canvas.pixels[33 * desktop.canvas.stride + 30] == catalina_button_normal_outer[20]
	}

	selected := ui2.Element{
		kind:         .button
		id:           'selected'
		frame:        ui2.rect(126, 10, 100, 28)
		native_style: true
		checked:      true
	}
	desktop.draw_button(&selected, 126, 10, 100, 28)
	unsafe {
		assert desktop.canvas.pixels[13 * desktop.canvas.stride + 146] == catalina_button_default_outer[0]
		assert desktop.canvas.pixels[14 * desktop.canvas.stride + 146] == catalina_button_default_inner[0]
		assert desktop.canvas.pixels[32 * desktop.canvas.stride + 146] == catalina_button_default_inner[18]
		assert desktop.canvas.pixels[33 * desktop.canvas.stride + 146] == catalina_button_default_outer[20]
	}

	pressed := ui2.Element{
		kind:         .button
		id:           'pressed'
		frame:        ui2.rect(242, 10, 100, 28)
		native_style: true
	}
	desktop.hover = 'pressed'
	desktop.buttons = button_left
	desktop.draw_button(&pressed, 242, 10, 100, 28)
	unsafe {
		assert desktop.canvas.pixels[13 * desktop.canvas.stride + 262] == catalina_button_pressed_outer[0]
		assert desktop.canvas.pixels[14 * desktop.canvas.stride + 262] == catalina_button_pressed_inner[0]
		assert desktop.canvas.pixels[32 * desktop.canvas.stride + 262] == catalina_button_pressed_inner[18]
		assert desktop.canvas.pixels[33 * desktop.canvas.stride + 262] == catalina_button_pressed_outer[20]
	}

	// A default action becomes white while another button is held.
	suppressed_default := ui2.Element{
		kind:         .button
		id:           'another-default'
		frame:        ui2.rect(126, 42, 100, 28)
		native_style: true
		checked:      true
	}
	desktop.draw_button(&suppressed_default, 126, 42, 100, 28)
	unsafe {
		assert desktop.canvas.pixels[45 * desktop.canvas.stride + 146] == catalina_button_normal_outer[0]
		assert desktop.canvas.pixels[46 * desktop.canvas.stride + 146] == catalina_button_face
	}
}

fn test_catalina_text_field_uses_measured_focus_ring_inset_and_caret() {
	mut desktop := Desktop{
		canvas:   new_scaled_canvas(150, 60, 150, 60, 1)
		fonts:    load_fonts()
		settings: Settings{
			theme: .macos
		}
	}
	defer {
		unsafe { free(desktop.canvas.pixels) }
	}
	desktop.canvas.clear(theme_macos.window_body)
	field := ui2.Element{
		kind:           .text_field
		id:             'temperature'
		text:           '4'
		frame:          ui2.rect(10, 10, 120, 42)
		text_style:     ui2.TextStyle{
			color: 0x123456
			size:  13
		}
		focused:        true
		text_selection: ui2.TextSelection{
			anchor: 1
			caret:  1
		}
	}
	desktop.draw_button(&field, 10, 10, 120, 42)
	// The 22-pixel bezel is vertically centred at y=20. Its four straight
	// rows are sampled directly from Catalina's native NSTextField.
	unsafe {
		assert desktop.canvas.pixels[17 * desktop.canvas.stride + 40] == catalina_text_focus_outer
		assert desktop.canvas.pixels[18 * desktop.canvas.stride + 40] == catalina_text_focus_ring
		assert desktop.canvas.pixels[19 * desktop.canvas.stride + 40] == catalina_text_focus_ring
		assert desktop.canvas.pixels[20 * desktop.canvas.stride + 40] == catalina_text_focus_edge
		assert desktop.canvas.pixels[21 * desktop.canvas.stride + 40] == catalina_control_face
	}
	face := desktop.face_for(field.text_style)
	caret_x := 10 + catalina_text_input_inset + face.text_width('4')
	unsafe {
		assert desktop.canvas.pixels[24 * desktop.canvas.stride + caret_x] == field.text_style.color
	}
}

fn test_application_protocol_preserves_text_focus_and_selection() {
	root := ui2.screen(0xffffff, [ui2.Element{
		kind:           .text_field
		id:             'temperature'
		text:           '4'
		focused:        true
		text_selection: ui2.TextSelection{
			anchor: 0
			caret:  1
		}
	}])
	mut encoded := []u8{}
	encode_app_element(root, mut encoded) or { panic(err) }
	decoded := decode_app_tree(encoded) or { panic(err) }
	field := decoded.children[0]
	assert field.focused
	assert field.text_selection.anchor == 0
	assert field.text_selection.caret == 1
	free_tree(root)
	free_tree(decoded)
	unsafe { encoded.free() }
}

fn test_catalina_native_button_rasterizes_curves_and_gradients_at_hidpi_scale() {
	mut desktop := Desktop{
		canvas:   new_scaled_canvas(120, 40, 240, 80, 2)
		settings: Settings{
			theme: .macos
		}
	}
	defer {
		unsafe { free(desktop.canvas.pixels) }
	}
	desktop.canvas.clear(theme_macos.window_body)
	button := ui2.Element{
		kind:         .button
		id:           'default'
		frame:        ui2.rect(10, 6, 100, 28)
		native_style: true
		checked:      true
	}
	desktop.draw_button(&button, 10, 6, 100, 28)

	// The two physical rows making up the first logical scanline are sampled
	// independently. A scaled 1x rounded rectangle would repeat the same row.
	bezel_top := 9 * 2
	center_x := 30 * 2
	unsafe {
		assert desktop.canvas.pixels[bezel_top * desktop.canvas.stride + center_x] == catalina_button_default_outer[0]
		assert desktop.canvas.pixels[(bezel_top + 1) * desktop.canvas.stride + center_x] != catalina_button_default_outer[0]
		assert desktop.canvas.pixels[(bezel_top + 2) * desktop.canvas.stride + center_x] == catalina_button_default_inner[0]
	}
}

fn test_catalina_native_button_casts_a_shadow_and_rings_focus() {
	mut desktop := Desktop{
		canvas:   new_scaled_canvas(260, 40, 260, 40, 1)
		settings: Settings{
			theme: .macos
		}
	}
	defer {
		unsafe { free(desktop.canvas.pixels) }
	}
	desktop.canvas.clear(theme_macos.window_body)
	plain := ui2.Element{
		kind:         .button
		id:           'plain'
		frame:        ui2.rect(10, 6, 100, 28)
		native_style: true
	}
	desktop.draw_button(&plain, 10, 6, 100, 28)
	focused := ui2.Element{
		kind:         .button
		id:           'focused'
		frame:        ui2.rect(140, 6, 100, 28)
		native_style: true
		focused:      true
	}
	desktop.draw_button(&focused, 140, 6, 100, 28)
	// Both bezels span rows 9..29. The colours are those of
	// docs/catalina-reference/push-buttons-focus-default.png.
	stride := desktop.canvas.stride
	unsafe {
		assert desktop.canvas.pixels[8 * stride + 60] == theme_macos.window_body
		assert desktop.canvas.pixels[30 * stride + 60] == 0xe5e5e5
		assert desktop.canvas.pixels[31 * stride + 60] == theme_macos.window_body
		for row in 6 .. 9 {
			assert desktop.canvas.pixels[row * stride + 190] == 0x82a5e9
		}
		assert desktop.canvas.pixels[9 * stride + 190] == 0x7093d7
		assert desktop.canvas.pixels[10 * stride + 190] == catalina_button_face
		for column in 137 .. 140 {
			assert desktop.canvas.pixels[19 * stride + column] == 0x82a5e9
		}
		assert desktop.canvas.pixels[19 * stride + 141] == catalina_button_face
		assert desktop.canvas.pixels[33 * stride + 190] == theme_macos.window_body
	}
}

fn test_catalina_inactive_window_drops_default_face_and_focus_ring() {
	mut desktop := Desktop{
		canvas:   new_scaled_canvas(380, 40, 380, 40, 1)
		settings: Settings{
			theme: .macos
		}
	}
	defer {
		unsafe { free(desktop.canvas.pixels) }
	}
	desktop.canvas.clear(theme_macos.window_body)
	desktop.inactive_window = true
	default_button := ui2.Element{
		kind:         .button
		id:           'open'
		frame:        ui2.rect(10, 6, 100, 28)
		native_style: true
		checked:      true
		focused:      true
	}
	desktop.draw_button(&default_button, 10, 6, 100, 28)
	// A selected choice is a state, not a default, and stays blue.
	choice := ui2.Element{
		kind:               .button
		id:                 'choice'
		frame:              ui2.rect(140, 6, 100, 28)
		native_style:       true
		checked:            true
		accessibility_role: 'radio'
	}
	desktop.draw_button(&choice, 140, 6, 100, 28)
	toggle := ui2.Element{
		kind:         .toggle_button
		id:           'toggle'
		frame:        ui2.rect(270, 6, 100, 28)
		native_style: true
		checked:      true
	}
	desktop.draw_button(&toggle, 270, 6, 100, 28)
	stride := desktop.canvas.stride
	unsafe {
		assert desktop.canvas.pixels[9 * stride + 60] == catalina_button_normal_outer[0]
		assert desktop.canvas.pixels[10 * stride + 60] == catalina_button_face
		assert desktop.canvas.pixels[8 * stride + 60] == theme_macos.window_body
		assert desktop.canvas.pixels[19 * stride + 8] == theme_macos.window_body
		assert desktop.canvas.pixels[10 * stride + 190] == catalina_button_default_inner[0]
		assert desktop.canvas.pixels[10 * stride + 320] == catalina_button_default_inner[0]
	}
}

fn test_catalina_window_frame_tells_its_buttons_whether_it_is_focused() {
	mut desktop := Desktop{
		canvas:   new_scaled_canvas(160, 80, 160, 80, 1)
		settings: Settings{
			theme: .macos
		}
	}
	defer {
		unsafe { free(desktop.canvas.pixels) }
	}
	for active in [false, true] {
		desktop.canvas.clear(theme_macos.window_body)
		button := ui2.Element{
			kind:         .button
			id:           'open'
			frame:        ui2.rect(10, 10, 100, 28)
			native_style: true
			checked:      true
		}
		window := ui2.Element{
			...ui2.view('win.1', ui2.rect(10, 10, 130, 50), ui2.BoxStyle{
				bg: theme_macos.window_body
			}, [button])
			focused: active
		}
		root := ui2.view('desktop', ui2.rect(0, 0, 160, 80), ui2.BoxStyle{
			transparent: true
		}, [window])
		desktop.render_element(&root, 0, 0, 0)
		// The bezel's top row is at 10 + 10 + 3.
		expected := if active {
			catalina_button_default_outer[0]
		} else {
			catalina_button_normal_outer[0]
		}
		unsafe {
			assert desktop.canvas.pixels[23 * desktop.canvas.stride + 60] == expected
		}
		assert !desktop.inactive_window
	}
}

fn test_catalina_directional_button_captions_are_visible_without_font_glyphs() {
	mut desktop := Desktop{
		canvas:   new_scaled_canvas(220, 44, 220, 44, 1)
		settings: Settings{
			theme: .macos
		}
	}
	defer {
		unsafe { free(desktop.canvas.pixels) }
	}
	desktop.canvas.clear(theme_macos.window_body)
	for index, caption in ['←', '↑', '→', '↓'] {
		x := 4 + index * 54
		button := ui2.Element{
			kind:         .button
			id:           'direction'
			text:         caption
			frame:        ui2.rect(f64(x), 8, 48, 28)
			native_style: true
		}
		desktop.draw_button(&button, x, 8, 48, 28)
		mut ink := 0
		for y := 8; y < 36; y++ {
			for sample_x := x; sample_x < x + 48; sample_x++ {
				if unsafe { desktop.canvas.pixels[y * desktop.canvas.stride + sample_x] } == catalina_button_text {
					ink++
				}
			}
		}
		assert ink >= 12
	}
	desktop.hover = 'direction'
	desktop.buttons = button_left
	pressed := ui2.Element{
		kind:         .button
		id:           'direction'
		text:         '↑'
		native_style: true
	}
	desktop.draw_button(&pressed, 4, 8, 48, 28)
	mut pressed_ink := 0
	for y := 8; y < 36; y++ {
		for x := 4; x < 52; x++ {
			if unsafe { desktop.canvas.pixels[y * desktop.canvas.stride + x] } == app_on_accent {
				pressed_ink++
			}
		}
	}
	assert pressed_ink >= 12
}

fn test_catalina_chrome_renders_measured_rows() {
	mut desktop := Desktop{
		canvas: new_scaled_canvas(640, 480, 640, 480, 1)
		fonts:  load_fonts()
		settings: Settings{
			theme:       .macos
			button_side: .left
		}
	}
	defer {
		unsafe { free(desktop.canvas.pixels) }
	}
	desktop.spawn('Inactive', .notes, 20, 20, 260, 160)
	desktop.spawn('Active', .welcome, 320, 20, 260, 160)
	root := desktop.build_tree()
	desktop.render(root)
	free_tree(root)

	// Away from text and controls, every native 22-pixel title-bar row has a
	// direct counterpart in the rendered frame.
	unsafe {
		assert desktop.canvas.pixels[20 * desktop.canvas.stride + 420] == 0xf3f3f3
		assert desktop.canvas.pixels[21 * desktop.canvas.stride + 420] == 0xe4e4e4
		assert desktop.canvas.pixels[40 * desktop.canvas.stride + 420] == 0xd1d1d1
		assert desktop.canvas.pixels[41 * desktop.canvas.stride + 420] == 0xababab
		assert desktop.canvas.pixels[20 * desktop.canvas.stride + 120] == 0xfbfbfb
		assert desktop.canvas.pixels[21 * desktop.canvas.stride + 120] == 0xf6f6f6
		assert desktop.canvas.pixels[40 * desktop.canvas.stride + 120] == 0xf6f6f6
		assert desktop.canvas.pixels[41 * desktop.canvas.stride + 120] == 0xd1d1d1
		assert desktop.canvas.pixels[31 * desktop.canvas.stride + 334] == 0xff5f57
		assert desktop.canvas.pixels[31 * desktop.canvas.stride + 34] == 0xdcdcdc
	}
}

fn test_selecting_catalina_theme_starts_with_controls_on_left() {
	mut desktop := Desktop{
		settings: Settings{
			theme:       .default_
			button_side: .right
		}
	}
	mut app := &SettingsApp{
		category: .theme
		desktop:  &desktop
	}
	app.handle('${settings_action_theme}1') or { panic(err) }
	assert desktop.settings.theme == .macos
	assert desktop.settings.button_side == .left
}

fn test_selecting_windows7_theme_puts_controls_on_right_and_offers_its_colours() {
	mut desktop := Desktop{
		settings: Settings{
			theme:       .macos
			button_side: .left
		}
	}
	mut app := &SettingsApp{
		category: .theme
		desktop:  &desktop
	}
	// The colours belong to the glass: no other theme shows them.
	begin_frame_elements()
	plain := app.theme_pane(480)
	mut swatches := 0
	for element in plain {
		if element.id.starts_with(settings_action_glass) {
			swatches++
		}
	}
	assert swatches == 0
	app.handle('${settings_action_theme}2') or { panic(err) }
	assert desktop.settings.theme == .windows7
	assert desktop.settings.button_side == .right
	assert desktop.settings.glass_color == 0
	begin_frame_elements()
	pane := app.theme_pane(480)
	mut selected := 0
	swatches = 0
	for element in pane {
		if element.id.starts_with(settings_action_glass) {
			// Sixteen swatches in two rows of eight, each showing its colour.
			index := swatches
			assert element.id == settings_glass_actions[index]
			assert element.children[0].box.bg == glass_colors[index].color
			assert int(element.frame.x + element.frame.width) <= 480 - settings_padding
			if index >= settings_glass_columns {
				assert element.frame.y > pane[pane.len - glass_colors.len].frame.y
			}
			if element.box.bg == app_accent {
				selected++
				assert index == 0
			}
			swatches++
		}
	}
	assert swatches == glass_colors.len && swatches == settings_glass_actions.len
	assert selected == 1
	app.handle('${settings_action_glass}7') or { panic(err) }
	assert desktop.settings.glass_color == 7
	assert desktop.settings.theme == .windows7
	app.handle('${settings_action_glass}15') or { panic(err) }
	assert desktop.settings.glass_color == 15
	// A swatch that does not exist chooses nothing.
	app.handle('${settings_action_glass}16') or { panic(err) }
	app.handle('${settings_action_glass}x') or { panic(err) }
	assert desktop.settings.glass_color == 15
	// Going back keeps the colour for the next time the glass is worn.
	app.handle('${settings_action_theme}0') or { panic(err) }
	assert desktop.settings.theme == .default_
	assert desktop.settings.glass_color == 15
}

fn test_windows7_theme_is_kept_from_programs_built_before_it() {
	glass := AppWireState{
		settings:        Settings{
			theme:       .windows7
			glass_color: 11
			language:    .ru
		}
		requested_scale: desktop_scale_100
	}
	// A program that knows the theme is told all of it, and believed.
	assert app_state_for_peer(glass, app_features, app_extended) == glass
	assert app_state_from_peer(glass, app_features, app_extended, Settings{}) == glass
	// One that does not is told the desktop wears its own look, which it can
	// read, and its answer does not undo the theme or the colour.
	old := app_features & ~app_feature_glass
	plain := app_state_for_peer(glass, old, app_extended)
	assert plain.settings.theme == .default_ && plain.settings.glass_color == 0
	assert plain.settings.language == .ru
	assert wire_theme(plain.settings) == 0
	assert app_state_from_peer(plain, old, app_extended, glass.settings) == glass
	// Its own choice of theme still counts.
	chosen := AppWireState{
		...plain
		settings: Settings{
			...plain.settings
			theme: .macos
		}
	}
	answered := app_state_from_peer(chosen, old, app_extended, glass.settings)
	assert answered.settings.theme == .macos && answered.settings.glass_color == 11
	macos := AppWireState{
		settings:        Settings{
			theme:       .macos
			glass_color: 3
		}
		requested_scale: desktop_scale_100
	}
	assert app_state_for_peer(macos, old, app_extended).settings.theme == .macos
	assert app_state_from_peer(app_state_for_peer(macos, old, app_extended), old, app_extended,
		macos.settings) == macos

	// Settings shown by a compositor without the glass does not offer it.
	mut desktop := Desktop{}
	mut app := &SettingsApp{
		category: .theme
		desktop:  &desktop
	}
	app_compositor_features = old
	begin_frame_elements()
	pane := app.theme_pane(480)
	for element in pane {
		assert element.id != 'settings.theme.2'
		assert !element.id.starts_with(settings_action_glass)
	}
	app.handle('${settings_action_theme}2') or { panic(err) }
	app.handle('${settings_action_glass}5') or { panic(err) }
	assert desktop.settings.theme == .default_ && desktop.settings.glass_color == 0
	app_compositor_features = app_features
	app.handle('${settings_action_theme}2') or { panic(err) }
	assert desktop.settings.theme == .windows7
}

fn test_selecting_windows_xp_theme_puts_controls_on_right() {
	mut desktop := Desktop{
		settings: Settings{
			theme:       .macos
			button_side: .left
			glass_color: 5
		}
	}
	mut app := &SettingsApp{
		category: .theme
		desktop:  &desktop
	}
	begin_frame_elements()
	pane := app.theme_pane(480)
	// Four themes in one row, each as wide as the next, inside the pane.
	mut choices := 0
	mut last_right := 0
	for element in pane {
		if element.id.starts_with(settings_action_theme) {
			assert int(element.frame.x) >= last_right
			if choices > 0 {
				assert int(element.frame.width) == int(pane[2].frame.width)
			}
			last_right = int(element.frame.x + element.frame.width)
			choices++
		}
	}
	assert choices == 4
	assert last_right <= 480 - settings_padding
	app.handle('${settings_action_theme}3') or { panic(err) }
	assert desktop.settings.theme == .windows_xp
	assert desktop.settings.button_side == .right
	// The glass colour is Windows 7's: it is neither offered nor lost.
	assert desktop.settings.glass_color == 5
	begin_frame_elements()
	for element in app.theme_pane(480) {
		assert !element.id.starts_with(settings_action_glass)
	}
	app.handle('${settings_action_theme}0') or { panic(err) }
	assert desktop.settings.theme == .default_
}

fn test_windows_xp_theme_is_kept_from_programs_built_before_it() {
	luna := AppWireState{
		settings:        Settings{
			theme:       .windows_xp
			glass_color: 9
			language:    .fr
		}
		requested_scale: desktop_scale_100
	}
	// A program says what it understands in its first response, after the
	// mark; one that says nothing, or something else, understands none of it.
	hello := app_hello()
	assert hello.len == 8 && app_hello_extended(hello) == app_extended
	assert app_extended & app_extended_luna != 0
	assert app_hello_extended([]u8{}) == 0
	assert app_hello_extended([u8(`V`), `E`, `X`, `T`, 1, 0, 0]) == 0
	assert app_hello_extended([u8(`T`), `E`, `X`, `T`, 1, 0, 0, 0]) == 0
	// One that knows the theme is told it, and believed.
	assert app_state_for_peer(luna, app_features, app_extended) == luna
	assert app_state_from_peer(luna, app_features, app_extended, Settings{}) == luna
	// One built before it reads the desktop's own look and keeps the glass
	// colour it does understand; its answer does not undo the theme.
	plain := app_state_for_peer(luna, app_features, 0)
	assert plain.settings.theme == .default_ && plain.settings.glass_color == 9
	assert plain.settings.language == .fr
	assert wire_theme_valid(wire_theme(plain.settings))
	assert app_state_from_peer(plain, app_features, 0, luna.settings) == luna
	// One built before the glass as well reads neither.
	oldest := app_features & ~app_feature_glass
	bare := app_state_for_peer(luna, oldest, 0)
	assert bare.settings.theme == .default_ && bare.settings.glass_color == 0
	assert app_state_from_peer(bare, oldest, 0, luna.settings) == luna
	// Windows 7 still reaches a program that knows it but not Windows XP.
	glass := AppWireState{
		settings:        Settings{
			theme:       .windows7
			glass_color: 4
		}
		requested_scale: desktop_scale_100
	}
	assert app_state_for_peer(glass, app_features, 0) == glass
	assert app_state_from_peer(glass, app_features, 0, glass.settings) == glass

	// An application told nothing at its start was started by a compositor
	// without the theme, and Settings there does not offer it.
	options := app_process_options(['vinix-settings', '--vinix-app=vinix-settings', '--request-fd=5',
		'--response-fd=6']) or { panic('no options') }
	assert options.extended == 0
	told := app_process_options(['vinix-settings', '--vinix-app=vinix-settings', '--request-fd=5',
		'--response-fd=6', '${app_extended_option}${app_extended}']) or { panic('no options') }
	assert told.extended == app_extended
	mut desktop := Desktop{}
	mut app := &SettingsApp{
		category: .theme
		desktop:  &desktop
	}
	app_compositor_extended = 0
	begin_frame_elements()
	for element in app.theme_pane(480) {
		assert element.id != 'settings.theme.3'
	}
	app.handle('${settings_action_theme}3') or { panic(err) }
	assert desktop.settings.theme == .default_
	app_compositor_extended = app_extended
	app.handle('${settings_action_theme}3') or { panic(err) }
	assert desktop.settings.theme == .windows_xp
}

fn test_theme_and_glass_colour_share_one_wire_field() {
	for theme in [ThemeKind.default_, ThemeKind.macos, ThemeKind.windows7, ThemeKind.windows_xp]! {
		for glass in [0, 7, 15]! {
			state := AppWireState{
				settings:        Settings{
					theme:       theme
					glass_color: glass
				}
				requested_scale: desktop_scale_100
			}
			mut encoded := []u8{}
			wire_put_state(mut encoded, state)
			mut reader := WireReader{
				data: encoded
			}
			decoded := wire_take_state(mut reader) or { panic(err) }
			assert reader.index == encoded.len
			assert decoded.settings.theme == theme
			assert decoded.settings.glass_color == glass
		}
	}
	// What a desktop built before the colour existed sends is still a theme.
	assert wire_theme(Settings{ theme: .macos }) == 1
	assert wire_theme_valid(0) && wire_theme_valid(1) && wire_theme_valid(2 | (15 << 8))
	assert wire_theme_valid(3) && wire_theme_valid(3 | (15 << 8))
	assert !wire_theme_valid(4) && !wire_theme_valid(-1) && !wire_theme_valid(16 << 8)
}

fn test_settings_missing_offline_readonly_and_stale_hits() {
	for failure in 0 .. 3 {
		mut app := fixture_app()
		match failure {
			0 {
				fixture_result = BacklightResult.unavailable
			}
			1 {
				fixture_state.online = false
			}
			else {
				fixture_state.writable = false
			}
		}
		// Simulate an enabled target from the frame before device loss.
		app.handle('settings.brightness.50') or { panic(err) }
		assert fixture_writes == 0
		root := app.build(ui2.rect(0, 0, 620, 376)) or { panic(err) }
		button := element_named(root, 'settings.brightness.50') or { panic('missing control') }
		assert !button.enabled
		refresh := element_named(root, 'settings.refresh') or { panic('missing Refresh') }
		assert refresh.enabled
	}
}

fn test_settings_missing_backlight_shows_boot_help_without_an_error_color() {
	mut app := fixture_app()
	fixture_result = .unavailable
	app.refresh()
	pane := app.display_pane(500)
	assert pane.any(it.text == tr('settings.display.error.unavailable')
		&& it.text_style.color == body_muted)
	assert pane.any(it.text == tr('settings.display.dcp_required'))
}

fn test_settings_unknown_readback_and_write_errors() {
	mut app := fixture_app()
	fixture_state.requested_nits = -1
	fixture_state.actual_nits = -1
	app.refresh()
	root := app.build(ui2.rect(0, 0, 620, 376)) or { panic(err) }
	increase := element_named(root, 'settings.increase') or { panic('missing increase') }
	assert !increase.enabled
	assert app.level_text == 'Unknown'
	app.handle('settings.increase') or { panic(err) }
	assert fixture_writes == 0
	fixture_write_result = .io
	app.handle('settings.brightness.50') or { panic(err) }
	assert fixture_writes == 1
	assert app.state.requested_nits == -1 && app.state.actual_nits == -1
	assert app.status_text().contains('failed')
	app.handle('settings.refresh') or { panic(err) }
	assert app.write_result == .ok && fixture_writes == 1
}

fn test_settings_steps_clamp_and_narrow_layout() {
	mut app := fixture_app()
	fixture_state.requested_nits = 400
	app.handle('settings.increase') or { panic(err) }
	assert fixture_percent == 100
	fixture_state.requested_nits = 2
	app.handle('settings.decrease') or { panic(err) }
	assert fixture_percent == 0
	root := app.build(ui2.rect(0, 0, 320, 200)) or { panic(err) }
	if _ := element_named(root, 'settings.brightness.50') {
		assert false, 'offscreen controls must not become hit targets'
	}
}

fn test_settings_wifi_toggle_scan_and_network_list() {
	mut app := wifi_fixture_app()
	wifi_index := settings_categories.index(SettingsCategory.wifi)
	assert wifi_index >= 0 && SettingsCategory.wifi.title() == 'Wi-Fi'
	app.handle('${settings_action_category}${wifi_index}') or { panic(err) }
	root := app.build(ui2.rect(0, 0, 620, 376)) or { panic(err) }
	toggle := element_named(root, settings_wifi_toggle) or { panic('missing Wi-Fi toggle') }
	scan := element_named(root, settings_wifi_scan) or { panic('missing Wi-Fi scan') }
	strong := element_named(root, 'settings.wifi.network.0') or { panic('missing strongest network') }
	detail := element_named(root, 'settings.wifi.detail.0') or { panic('missing network detail') }
	assert toggle.enabled && toggle.text == 'Turn off' && scan.enabled
	assert strong.text == 'Strong' && detail.text.contains('Secured') && detail.text.contains('-38 dBm')
	next := element_named(root, settings_wifi_next) or { panic('missing Wi-Fi next button') }
	assert next.enabled
	app.handle(settings_wifi_next) or { panic(err) }
	assert app.wifi_offset > 0
	paged := app.build(ui2.rect(0, 0, 620, 376)) or { panic(err) }
	previous := element_named(paged, settings_wifi_previous) or { panic('missing Wi-Fi previous button') }
	assert previous.enabled
	app.handle(settings_wifi_toggle) or { panic(err) }
	assert fixture_wifi_radios == 1 && !fixture_wifi_enabled && !app.wifi_state.radio_on
	off := app.build(ui2.rect(0, 0, 620, 376)) or { panic(err) }
	off_toggle := element_named(off, settings_wifi_toggle) or { panic('missing off toggle') }
	off_scan := element_named(off, settings_wifi_scan) or { panic('missing disabled scan') }
	assert off_toggle.text == 'Turn on' && !off_scan.enabled
	app.handle(settings_wifi_toggle) or { panic(err) }
	app.handle(settings_wifi_scan) or { panic(err) }
	assert fixture_wifi_radios == 2 && fixture_wifi_enabled && fixture_wifi_scans == 1
	assert app.wifi_state.scanning
}

fn test_settings_wifi_failures_stale_targets_and_narrow_layout() {
	mut app := wifi_fixture_app()
	wifi_index := settings_categories.index(SettingsCategory.wifi)
	app.handle('${settings_action_category}${wifi_index}') or { panic(err) }
	fixture_wifi_state.writable = false
	app.handle(settings_wifi_toggle) or { panic(err) }
	assert fixture_wifi_radios == 0
	fixture_wifi_state.writable = true
	fixture_wifi_action = .io
	app.handle(settings_wifi_scan) or { panic(err) }
	assert fixture_wifi_scans == 1 && app.wifi_status_text().contains('failed')
	fixture_wifi_result = .unavailable
	app.handle(settings_wifi_refresh) or { panic(err) }
	missing := app.build(ui2.rect(0, 0, 620, 376)) or { panic(err) }
	toggle := element_named(missing, settings_wifi_toggle) or { panic('missing Wi-Fi toggle') }
	assert !toggle.enabled && app.wifi_status_text().contains('vinix.apple_wifi=1')
	narrow := app.build(ui2.rect(0, 0, 320, 200)) or { panic(err) }
	if _ := element_named(narrow, settings_wifi_toggle) {
		assert false, 'offscreen Wi-Fi controls must not become hit targets'
	}
}

fn finish_wifi_fixture_job(mut app SettingsApp) {
	for _ in 0 .. 500 {
		if app.poll() { return }
		time.sleep(time.millisecond)
	}
	panic('Wi-Fi join worker did not finish')
}

fn test_settings_wifi_connects_selected_network_even_after_scan_reorders() {
	mut app := wifi_fixture_app()
	app.choose_category(.wifi)
	root := app.build(ui2.rect(0, 0, 620, 376)) or { panic(err) }
	strong_action := app.wifi_join_actions[0].clone()
	connect := element_named(root, strong_action) or { panic('missing Connect button') }
	assert connect.enabled && connect.text == 'Connect'
	// A readback between painting and handling the click must not retarget it.
	fixture_wifi_state.networks[0].rssi = -20
	app.refresh_wifi()
	app.handle(strong_action) or { panic(err) }
	assert app.wifi_target_name == 'Strong'
	app.key_input('a\x7f\x1b[A')
	app.paste_input('test passwor')
	prompt := app.build(ui2.rect(0, 0, 620, 376)) or { panic(err) }
	field := element_named(prompt, settings_wifi_password) or { panic('missing Wi-Fi password field') }
	submit := element_named(prompt, settings_wifi_submit) or { panic('missing Wi-Fi submit button') }
	assert field.text == '************' && submit.enabled
	app.key_input('d\r')
	assert app.wifi_target_name == '' && app.wifi_password_len == 0
	for byte in app.wifi_password { assert byte == 0 }
	assert app.wifi_status_text() == tr('settings.wifi.state.connecting')
	finish_wifi_fixture_job(mut app)
	assert fixture_wifi_joins == 1 && fixture_wifi_password_len == 13
	assert fixture_wifi_joined.ssid[..6].bytestr() == 'Strong'
	assert app.wifi_join_pending && !app.wifi_can_join()
	fixture_wifi_state.driver_state = 5
	assert app.poll_wifi(app.wifi_last_poll_ms + 1000)
	assert !app.wifi_join_pending && app.wifi_status_text() == tr('settings.wifi.state.authenticated')
}

fn test_settings_wifi_open_join_failure_and_password_cancel() {
	mut app := wifi_fixture_app()
	fixture_wifi_state.adapter = .qca9377
	app.choose_category(.wifi)
	app.handle(app.wifi_join_actions[0]) or { panic(err) }
	app.paste_input('test password')
	app.key_input('\x1b')
	assert app.wifi_target_name == '' && app.wifi_password_len == 0 && fixture_wifi_joins == 0
	for byte in app.wifi_password { assert byte == 0 }
	app.handle(app.wifi_join_actions[1]) or { panic(err) }
	assert app.wifi_target_name == ''
	finish_wifi_fixture_job(mut app)
	assert fixture_wifi_joins == 1 && fixture_wifi_password_len == 0
	assert fixture_wifi_joined.ssid[..4].bytestr() == 'Open'
	fixture_wifi_state.driver_state = 6
	fixture_wifi_state.station_failed = true
	assert app.poll_wifi(app.wifi_last_poll_ms + 1000)
	assert app.wifi_can_join() && app.wifi_status_text() == tr('settings.wifi.join.failed')
}

fn wallpaper_test_light(color u32) int {
	return int((color >> 16) & 0xff) + int((color >> 8) & 0xff) + int(color & 0xff)
}

fn wallpaper_test_place(name string) int {
	for index, color in wallpaper_colors {
		if color.name == name {
			return index
		}
	}
	return -1
}

fn test_the_default_wallpaper_is_black_and_midnight_is_kept() {
	assert wallpaper_colors[Settings{}.wallpaper_color].name == 'Black'
	midnight := wallpaper_colors[wallpaper_midnight]
	assert midnight.name == 'Midnight' && midnight.top == 0x141d33 && midnight.bottom == 0x3c5a86
	// Preferences name a colour by its place, so none of these may move.
	for index, name in ['Black', 'Slate', 'Forest', 'Plum', 'Ember', 'Graphite', 'Midnight', 'Ink',
		'Carbon', 'Eclipse']! {
		assert wallpaper_test_place(name) == index, name
	}
	// Terminal's body, the darkest, shows against every one of the dark ones.
	for name in ['Black', 'Ink', 'Carbon', 'Eclipse']! {
		color := wallpaper_colors[wallpaper_test_place(name)]
		assert color.top != color.bottom, name
		for shade in [color.top, color.bottom]! {
			assert wallpaper_test_light(shade) < wallpaper_test_light(terminal_bg), name
		}
	}
}

fn test_wallpaper_rows_show_no_bands() {
	for color in wallpaper_colors {
		for height in [480, 800, 1080]! {
			mut run := 1
			mut falling := 0
			mut rising := 0
			for y in 0 .. height {
				row := wallpaper_row(color, y, height)
				for shift in [u32(16), 8, 0]! {
					top := int((color.top >> shift) & 0xff)
					bottom := int((color.bottom >> shift) & 0xff)
					value := int((row >> shift) & 0xff)
					// Never outside the gradient, and a flat colour stays exact.
					assert value >= if top < bottom { top } else { bottom }
					assert value <= if top > bottom { top } else { bottom }
					if y > 0 {
						step := value - int((wallpaper_row(color, y - 1, height) >> shift) & 0xff)
						assert step >= -2 && step <= 2, color.name
					}
				}
				if y > 0 && color.top != color.bottom {
					before := wallpaper_row(color, y - 1, height)
					run = if row == before { run + 1 } else { 1 }
					// Undithered, one shade of Black fills 34 rows of 1080.
					assert run <= 16, '${color.name}: ${run} rows alike at ${y} of ${height}'
					if wallpaper_test_light(row) > wallpaper_test_light(before) {
						rising++
					} else if wallpaper_test_light(row) < wallpaper_test_light(before) {
						falling++
					}
				}
			}
			assert color.top == color.bottom || (rising > 0 && falling > 0), color.name
		}
	}
}

fn test_wallpaper_pane_shows_each_colours_gradient_and_chooses_it() {
	mut desktop := Desktop{}
	mut app := SettingsApp{
		desktop:  &desktop
		category: .wallpaper
	}
	root := app.build(ui2.rect(0, 0, 620, 376)) or { panic(err) }
	for index, color in wallpaper_colors {
		swatch := element_named(root, '${settings_action_color}${index}') or { panic('missing ${color.name}') }
		assert swatch.frame.x >= settings_padding
		assert swatch.frame.x + swatch.frame.width <= 620 - settings_sidebar_span(620) - settings_padding
		// Two rows hold them all.
		assert swatch.frame.y <= settings_padding + 24 + swatch.frame.height + settings_row_gap
		assert swatch.children.len == settings_wallpaper_strips + 2
		assert swatch.children[2].box.bg == color.top
		assert swatch.children.last().box.bg == color.bottom
		mut under := 7.0
		for strip in swatch.children[2..] {
			assert strip.frame.y == under && strip.frame.height > 0
			under += strip.frame.height
		}
		assert under == swatch.frame.height - 7
	}
	for narrow in [320, 180]! {
		tree := app.build(ui2.rect(0, 0, narrow, 200)) or { panic(err) }
		swatch := element_named(tree, '${settings_action_color}0') or { panic('missing a narrow swatch') }
		for child in swatch.children {
			assert child.frame.width >= 0 && child.frame.height >= 0
		}
	}
	app.handle('${settings_action_color}${wallpaper_midnight}') or { panic(err) }
	assert app.desktop.settings.wallpaper_color == wallpaper_midnight
	assert app.desktop.settings.wallpaper_image == -1
	app.handle('${settings_action_color}${wallpaper_colors.len}') or { panic(err) }
	assert app.desktop.settings.wallpaper_color == wallpaper_midnight
}

fn test_wallpaper_pane_offers_an_older_desktop_only_what_it_paints() {
	saved := app_compositor_extended
	defer { app_compositor_extended = saved }
	app_compositor_extended = app_extended & ~app_extended_wallpapers
	mut desktop := Desktop{}
	mut app := SettingsApp{
		desktop:  &desktop
		category: .wallpaper
	}
	root := app.build(ui2.rect(0, 0, 620, 376)) or { panic(err) }
	first := element_named(root, '${settings_action_color}0') or { panic('missing the first colour') }
	assert first.children[2].box.bg == wallpaper_colors[wallpaper_midnight].top
	if _ := element_named(root, '${settings_action_color}${wallpaper_colors_older}') {
		assert false, 'an older desktop does not have this colour'
	}
	before := app.desktop.settings.wallpaper_color
	app.handle('${settings_action_color}${wallpaper_colors_older}') or { panic(err) }
	assert app.desktop.settings.wallpaper_color == before
}
