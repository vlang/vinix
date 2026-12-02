// SPDX-License-Identifier: MIT
module main

import gg
import os
import sokol.sapp
import sokol.sgl
import ui2
import ui2_compat as ui

const vinix_composer_id = 'fusecode-composer'

__global vinix_modifiers = u32(0)
__global vinix_focused = true
__global vinix_composer_focused = true
__global vinix_stop_visible = false

fn vinix_run() {
	windows_events = map[string]int{}
	windows_selectors = chan string{cap: 16}
	init_legacy_canvas_window()
	if mut input := g_app.window.get[ui.TextBox]('input') {
		input.native_w.handle = C.fc_composer()
	}
	if mut stop := g_app.window.get[ui.Button]('btn_stop') {
		stop.native_w.handle = C.fc_stop_button()
	}
	sapp.vinix_before_close(vinix_canvas_cleanup)
	g_app.window.ui.gg.run()
}

fn new_platform_canvas_context() &gg.Context {
	return gg.new_context(
		width:          ui2_window_width
		height:         ui2_window_height
		min_width:      520
		min_height:     340
		window_title:   'FuseCode'
		bg_color:       theme().bg
		font_path:      os.getenv('UI2_FONT')
		custom_bold_font_path: os.getenv('UI2_FONT_BOLD')
		frame_fn:       vinix_canvas_frame
		event_fn:       vinix_canvas_event
	)
}

fn canvas_create_image(ctx &gg.Context, path string) !gg.Image {
	mut device := unsafe { &gg.Context(ctx) }
	return device.create_image(path)
}

fn install_legacy_canvas_view() bool {
	return g_app != unsafe { nil } && g_app.window != unsafe { nil }
}

fn canvas_draw_rect_empty(ctx &gg.Context, x f32, y f32, w f32, h f32, color gg.Color) {
	ctx.draw_rect_empty(x, y, w, h, color)
}

fn canvas_draw_rounded_rect_filled(ctx &gg.Context, x f32, y f32, w f32, h f32, radius f32, color gg.Color) {
	ctx.draw_rounded_rect_filled(x, y, w, h, radius, color)
}

fn canvas_begin_clip(_ &gg.Context, x int, y int, w int, h int) {
	sgl.scissor_rect(x, y, w, h, true)
}

fn canvas_end_clip() {
	size := gg.window_size()
	sgl.scissor_rect(0, 0, size.width, size.height, true)
}

fn maybe_capture_legacy_canvas_screenshot() {}

fn vinix_canvas_frame(_ voidptr) {
	select {
		selector := <-windows_selectors {
			if selector == 'showAccountLoginUrlAction:' {
				show_account_login_url_dialog(account_login_prompt)
			}
		}
		else {}
	}
	ctx := g_app.window.ui.gg
	size := gg.window_size()
	ctx.begin()
	draw_legacy_canvas(size.width, size.height)
	vinix_draw_composer(ctx)
	ctx.end()
}

fn vinix_color(color gg.Color) u32 {
	return u32(color.r) << 16 | u32(color.g) << 8 | u32(color.b)
}

fn vinix_draw_composer(ctx &gg.Context) {
	row := g_app.window.get[ui.Stack]('input_row') or { return }
	t := theme()
	button_x := row.x + row.width - 80
	editor := ui2.text_area(vinix_composer_id, ui2.text(vinix_composer_id),
		ui2.rect(row.x + 8, row.y + 6, button_x - row.x - 16, row.height - 12),
		ui2.BoxStyle{bg: vinix_color(t.bg), radius: 4},
		ui2.TextStyle{color: vinix_color(t.text), size: 15})
	button := ui2.button('fusecode-send', if vinix_stop_visible { 'Stop' } else { 'Send' },
		ui2.rect(button_x, row.y + 6, 72, row.height - 12),
		ui2.BoxStyle{bg: 0x3869a8, radius: 4}, ui2.TextStyle{color: 0xffffff, size: 14, align: .center})
	ui2.draw_embedded_elements(ctx, [editor, button], map[string]int{}, vinix_composer_action)
	if vinix_composer_focused && !windows_find_active && ui2.focused_id() != vinix_composer_id {
		ui2.focus(vinix_composer_id)
	}
}

fn vinix_composer_action(id string) {
	if id == 'fusecode-send' {
		if vinix_stop_visible {
			fusecode_canvas_stop()
		} else {
			windows_events['enter_pressed'] = 1
		}
	}
	if id == vinix_composer_id {
		vinix_composer_focused = true
	}
}

fn vinix_canvas_event(event &gg.Event, _ voidptr) {
	vinix_modifiers = event.modifiers
	if event.typ == .focused || event.typ == .unfocused {
		vinix_focused = event.typ == .focused
	}
	if event.typ == .key_down {
		ctrl := event.modifiers & 10 != 0
		shift := event.modifiers & 1 != 0
		if event.key_code == .enter && ui2.focused_id() == vinix_composer_id && !windows_find_active {
			if ctrl || (!shift && !g_app.submit_with_cmd_enter) {
				windows_events['enter_pressed'] = 1
				return
			}
		} else if ctrl && event.key_code in [.n, .f, .k, .comma, .o, .r] {
			windows_key(int(event.key_code), true, shift)
			return
		}
	}
	if ui2.embedded_elements_event(event) {
		return
	}
	match event.typ {
		.mouse_move { fusecode_canvas_mouse_move(event.mouse_x, event.mouse_y, event.modifiers) }
		.mouse_down {
			vinix_composer_focused = false
			ui2.blur_embedded_textbox()
			fusecode_canvas_mouse_down(int(event.mouse_x), int(event.mouse_y), int(event.mouse_button), event.modifiers, 1)
		}
		.mouse_up {
			fusecode_canvas_mouse_up(int(event.mouse_x), int(event.mouse_y), int(event.mouse_button), event.modifiers)
		}
		.mouse_scroll {
			fusecode_canvas_scroll(event.scroll_x, event.scroll_y, event.mouse_x, event.mouse_y, 0, 0,
				event.modifiers & 1 != 0, event.modifiers & 4 != 0, event.modifiers & 2 != 0)
		}
		.key_down { windows_key(int(event.key_code), event.modifiers & 10 != 0, event.modifiers & 1 != 0) }
		.char {
			if windows_find_active { windows_char(event.char_code) }
		}
		else {}
	}
}

fn vinix_canvas_cleanup() {
	flush_dirty_sessions()
	kill_all_tracked_sessions()
}
