// Copyright (c) 2026 Alexander Medvednikov. All rights reserved.
// Use of this source code is governed by a GPL v2 license
// that can be found in the LICENSE file.

// SPDX-License-Identifier: GPL-2.0-or-later
// What the desktop draws with: the choice, what is tried for it, Settings'
// Graphics pane, and that a scene recorded for a GPU comes out as it does drawn
// at once.
@[has_globals]
module main

import gfx
import os
import ui2

__global (
	renderer_test_status string
)

fn renderer_test_read() RendererStatus {
	return parse_renderer_status(renderer_test_status)
}

const renderer_pane_action = '${settings_action_category}${settings_categories.index(SettingsCategory.graphics)}'

fn renderer_test_find(elements []ui2.Element, id string) ?ui2.Element {
	for element in elements {
		if element.id == id {
			return element
		}
		if found := renderer_test_find(element.children, id) {
			return found
		}
	}
	return none
}

fn renderer_test_text(elements []ui2.Element, text string) bool {
	for element in elements {
		if element.text == text || renderer_test_text(element.children, text) {
			return true
		}
	}
	return false
}

fn renderer_test_app(mut desktop Desktop) &SettingsApp {
	app_compositor_extended = app_extended
	mut app := &SettingsApp{
		desktop:       desktop
		graphics_read: renderer_test_read
	}
	app.handle(renderer_pane_action) or { panic(err) }
	return app
}

fn renderer_test_build(mut app SettingsApp) ui2.Element {
	app.graphics_initialized = false
	return app.build(ui2.rect(0, 0, 696, 410)) or { panic(err) }
}

fn test_renderer_codes_round_trip() {
	for renderer in renderers {
		assert renderer_from_code(renderer.code())? == renderer
	}
	assert renderers.len == int(Renderer.software) + 1
	if _ := renderer_from_code('opengl') {
		assert false
	}
}

fn test_renderer_candidates_end_at_the_cpu() {
	assert renderer_candidates(.automatic) == [Renderer.gfx, .mesa, .software]!
	for renderer in renderers {
		candidates := renderer_candidates(renderer)
		assert candidates[2] == .software
		assert renderer == .automatic || candidates[0] == renderer
	}
}

fn test_renderer_preference_is_kept() {
	for renderer in renderers {
		record := desktop_encode_preferences(DesktopPreferences{
			settings: Settings{
				renderer: renderer
			}
		})?
		assert desktop_parse_preferences(record)?.settings.renderer == renderer
	}
	assert desktop_parse_preferences('version=1\n')?.settings.renderer == .automatic
	assert desktop_parse_preferences('version=1\nrenderer=mesa\n')?.settings.renderer == .mesa
	for bad in ['version=1\nrenderer=metal\n', 'version=1\nrenderer=\n',
		'version=1\nrenderer=gfx\nrenderer=gfx\n'] {
		if _ := desktop_parse_preferences(bad) {
			assert false, bad
		}
	}
}

fn test_renderer_crosses_the_application_wire() {
	for renderer in renderers {
		for speed in [100, 50, 400] {
			for restart in [false, true] {
				state := AppWireState{
					settings:        Settings{
						renderer:      renderer
						pointer_speed: speed
						power_profile: .power_saver
					}
					requested_scale: desktop_scale_100
					restart_desktop: restart
				}
				value := wire_power(state.settings) | (if restart { wire_restart_desktop } else { 0 })
				assert wire_power_valid(value)
				mut out := []u8{}
				wire_put_state(mut out, state)
				mut reader := WireReader{
					data: out
				}
				back := wire_take_state(mut reader) or { panic(err) }
				assert back.settings.renderer == renderer && back.settings.pointer_speed == speed
				assert back.settings.power_profile == .power_saver && back.restart_desktop == restart
			}
		}
	}
	// A fifth renderer, and bits above the request.
	assert !wire_power_valid(4 << wire_renderer_shift)
	assert !wire_power_valid(1 << 24)
	assert !wire_power_valid(-1)
}

// A program that does not know the choice is told the default, and what it
// answers does not change it.
fn test_renderer_survives_a_peer_without_it() {
	old := app_extended & ~app_extended_renderer
	current := Settings{
		renderer: .mesa
	}
	state := AppWireState{
		settings: current
	}
	told := app_state_for_peer(state, app_features, old)
	assert told.settings.renderer == .automatic
	assert app_state_from_peer(told, app_features, old, current).settings.renderer == .mesa
	assert app_state_for_peer(state, app_features, app_extended) == state
	assert app_state_from_peer(state, app_features, app_extended, Settings{}).settings.renderer == .mesa
}

fn test_renderer_status_is_read_back() {
	status := parse_renderer_status('mesa\nsoftware\nCPU\ninstalled\nwaiting\nMesa has no GPU to draw with\n')
	assert status.known && status.choice == .mesa && status.active == .software
	assert status.device == 'CPU' && status.installed && status.waiting
	assert status.problem == 'Mesa has no GPU to draw with'
	plain := parse_renderer_status('auto\ngfx\nApple G13G (M1)\nmissing\ncurrent\n\n')
	assert plain.known && plain.active == .gfx && !plain.installed && !plain.waiting
	assert plain.problem == ''
	for bad in ['', 'auto\n', 'auto\ngfx\nGPU\nmissing\n', 'x\ngfx\nGPU\nmissing\ncurrent\n\n'] {
		assert !parse_renderer_status(bad).known
	}
}

// A start that ended before the GPU had drawn anything is not repeated.
fn test_renderer_attempt_is_remembered_until_it_works() {
	renderer_write_attempts(0)
	assert renderer_failed_attempts() == 0
	renderer_begin_attempt(.gfx)
	renderer_begin_attempt(.mesa)
	assert renderer_failed_attempts() == u32(1) << int(Renderer.gfx) | u32(1) << int(Renderer.mesa)
	// A start that ended well forgets its own and no other's.
	renderer_end_attempt()
	assert renderer_failed_attempts() == u32(1) << int(Renderer.gfx)
	renderer_end_attempt()
	assert renderer_failed_attempts() == u32(1) << int(Renderer.gfx)
	desktop_select_renderer(.gfx, false)
	assert desktop_renderer.active == .software
	assert desktop_renderer.problem.contains('did not survive')
	assert renderer_failed_attempts() == u32(1) << int(Renderer.gfx)
	renderer_write_attempts(0)
	assert !os.exists(renderer_attempt_path())
	// An attempt that cannot be recorded is said to be, and nothing is left.
	assert renderer_begin_attempt(.gfx)
	renderer_end_attempt()
	assert !os.exists(renderer_attempt_path())
	// Nothing is left behind by a GPU that does not open.
	desktop_select_renderer(.gfx, false)
	assert desktop_renderer.active == .software && desktop_renderer.problem != ''
	assert !os.exists(renderer_attempt_path())
	desktop_select_renderer(.software, false)
	assert desktop_renderer.problem == ''
}

fn test_graphics_pane_offers_and_chooses() {
	mut desktop := Desktop{}
	mut app := renderer_test_app(mut desktop)
	renderer_test_status = 'auto\ngfx\nApple G13G (M1)\ninstalled\ncurrent\n\n'
	screen := renderer_test_build(mut app)
	for index, action in settings_renderer_actions {
		choice := renderer_test_find(screen.children, action) or { panic('no ${action}') }
		assert choice.enabled && choice.checked == (index == 0)
	}
	assert renderer_test_text(screen.children, 'Apple G13G (M1)')
	assert renderer_test_text(screen.children, tr('settings.graphics.gfx'))
	if _ := renderer_test_find(screen.children, settings_renderer_restart) {
		assert false
	}
	for index, action in settings_renderer_actions {
		app.handle(action) or { panic(err) }
		assert desktop.settings.renderer == renderers[index]
		after := renderer_test_build(mut app)
		assert (renderer_test_find(after.children, action) or { panic('missing') }).checked
	}
	// Without Mesa's desktop that choice is shown and cannot be made.
	desktop.settings.renderer = .automatic
	renderer_test_status = 'auto\nsoftware\nCPU\nmissing\ncurrent\n\n'
	without := renderer_test_build(mut app)
	mesa := renderer_test_find(without.children, settings_renderer_actions[2]) or { panic('missing') }
	assert !mesa.enabled
	assert renderer_test_text(without.children, tr('settings.graphics.cpu'))
	app.handle(settings_renderer_actions[2]) or { panic(err) }
	assert desktop.settings.renderer == .automatic
}

fn test_graphics_pane_asks_for_a_restart_only_while_one_is_due() {
	mut desktop := Desktop{}
	mut app := renderer_test_app(mut desktop)
	renderer_test_status = 'mesa\nsoftware\nCPU\ninstalled\ncurrent\nMesa has no GPU to draw with\n'
	screen := renderer_test_build(mut app)
	assert renderer_test_text(screen.children, 'Mesa has no GPU to draw with')
	app.handle(settings_renderer_restart) or { panic(err) }
	assert !desktop.restart_requested
	renderer_test_status = 'mesa\ngfx\nApple G13G (M1)\ninstalled\nwaiting\n\n'
	waiting := renderer_test_build(mut app)
	button := renderer_test_find(waiting.children, settings_renderer_restart) or { panic('no button') }
	assert button.enabled
	app.handle(settings_renderer_restart) or { panic(err) }
	assert desktop.restart_requested
	// The compositor that gets the request ends its loop for a new start.
	mut compositor := Desktop{}
	apply_app_state(mut compositor, AppWireState{
		settings:        Settings{
			renderer: .mesa
		}
		restart_desktop: true
	})
	assert !compositor.running && compositor.power == .reload_desktop
	assert compositor.settings.renderer == .mesa
}

// A compositor that does not know the choice.
fn test_graphics_pane_without_the_feature() {
	mut desktop := Desktop{}
	mut app := renderer_test_app(mut desktop)
	app_compositor_extended = app_extended & ~app_extended_renderer
	renderer_test_status = ''
	screen := renderer_test_build(mut app)
	for action in settings_renderer_actions {
		assert !(renderer_test_find(screen.children, action) or { panic('missing') }).enabled
		app.handle(action) or { panic(err) }
	}
	assert desktop.settings.renderer == .automatic
	assert renderer_test_text(screen.children, tr('settings.graphics.restart_desktop'))
	app_compositor_extended = app_extended
}

// ── Recording ──────────────────────────────────────────────────────

struct RendererRandom {
mut:
	state u64 = 88172645463325252
}

fn (mut g RendererRandom) below(limit int) int {
	g.state ^= g.state << 13
	g.state ^= g.state >> 7
	g.state ^= g.state << 17
	return int((g.state >> 11) % u64(limit))
}

// renderer_test_draw draws everything a canvas can, at random places.
fn renderer_test_draw(mut g RendererRandom, mut c Canvas, font &FontFace, image []u32, count int) {
	for _ in 0 .. count {
		x := g.below(c.width + 20) - 10
		y := g.below(c.height + 20) - 10
		w := 1 + g.below(90)
		h := 1 + g.below(70)
		radius := g.below(16)
		color := u32(g.below(1 << 24))
		alpha := u32(g.below(256))
		mut saved := c.clip
		if g.below(3) == 0 {
			saved = c.push_clip_round_rect(g.below(60), g.below(60), 40 + g.below(120), 40 + g.below(90),
				g.below(14))
		}
		match g.below(17) {
			16 { c.fill_logical_rows(image[..c.height - 40]) }
			0 { c.fill_rect(x, y, w, h, color) }
			1 { c.blend_rect(x, y, w, h, color, alpha) }
			2 { c.fill_round_rect(x, y, w, h, radius, color) }
			3 { c.blend_round_rect(x, y, w, h, radius, color, alpha) }
			4 { c.stroke_round_rect(x, y, w, h, radius, color, alpha) }
			5 { c.blend_native_round_ring(x, y, w, h, radius, 2, color, alpha) }
			6 { c.drop_shadow_behind(x, y, w, h, radius, 7, alpha) }
			7 { c.drop_shadow(x, y, w, h, radius, 5, alpha) }
			8 { c.fill_circle(x, y, 1 + g.below(20), color) }
			9 { c.draw_text(font, x, y, 'Vinix draws Ω text', color) }
			10 { c.copy_logical_patch(image, x, y, 40, 30) }
			11 { c.vertical_gradient(x, y, w, h, color, color ^ 0xffffff) }
			12 { c.draw_line(x, y, x + w, y + h, color, 1 + g.below(3)) }
			13 { c.draw_download_icon(x, y, w, h, color) }
			14 { c.fill_stroke_hidpi_circle(x, y, 12, 12, 1, color, color ^ 0x808080) }
			else {
				// Read what is there and draw with it, as a battery does.
				if x >= 0 && y >= 0 && x < c.width && y < c.height {
					c.fill_rect(x, y, w, h, c.logical_pixel(x, y))
				}
			}
		}
		c.restore_clip(saved)
	}
}

fn renderer_test_pixels(mut g RendererRandom, c &Canvas) {
	for i in 0 .. c.stride * c.physical_height {
		unsafe {
			c.pixels[i] = u32(g.below(1 << 24))
		}
	}
}

// The scene recorded whole, and drawn at its end, is the scene drawn primitive
// by primitive.
fn test_recorded_scenes_have_the_same_pixels() {
	mut g := RendererRandom{}
	mut image := []u32{len: 40 * 30}
	for i in 0 .. image.len {
		image[i] = u32(g.below(1 << 24))
	}
	for scale in [1, 2] {
		fonts := load_fonts_for_scale(scale)
		for round in 0 .. 25 {
			count := 1 + g.below(60)
			seed := g.state
			desktop_select_renderer(.software, false)
			mut direct := new_screen_canvas(220, 160, 220 * scale, 160 * scale, scale)
			assert direct.gpu_address == 0
			renderer_test_pixels(mut g, &direct)
			direct.begin_scene()
			assert !desktop_gfx_recording
			renderer_test_draw(mut g, mut direct, &fonts[0], image, count)
			direct.end_scene()
			after := g.state

			desktop_gfx_close()
			desktop_gfx_use(gfx.recording_device())
			g.state = seed
			mut recorded := new_screen_canvas(220, 160, 220 * scale, 160 * scale, scale)
			assert recorded.gpu_address != 0
			for y in 0 .. 160 * scale {
				for x in 0 .. 220 * scale {
					unsafe {
						recorded.pixels[y * recorded.stride + x] = u32(g.below(1 << 24))
					}
				}
			}
			recorded.begin_scene()
			assert desktop_gfx_recording
			renderer_test_draw(mut g, mut recorded, &fonts[0], image, count)
			recorded.end_scene()
			assert !desktop_gfx_recording && desktop_patches_open == 0
			assert g.state == after
			for y in 0 .. 160 * scale {
				for x in 0 .. 220 * scale {
					a := unsafe { direct.pixels[y * direct.stride + x] } & 0xffffff
					b := unsafe { recorded.pixels[y * recorded.stride + x] } & 0xffffff
					assert a == b, 'scale ${scale}, round ${round}, pixel ${x},${y}: ${a:06x} drawn, ${b:06x} recorded'
				}
			}
			recorded.release()
			direct.release()
			desktop_gfx_close()
		}
	}
	desktop_select_renderer(.software, false)
}

// Frame after frame uses the same scratch memory.
fn test_recorded_scenes_do_not_grow() {
	desktop_gfx_close()
	desktop_gfx_use(gfx.recording_device())
	fonts := load_fonts_for_scale(2)
	image := []u32{len: 40 * 30, init: u32(index)}
	mut canvas := new_screen_canvas(220, 160, 440, 320, 2)
	mut first := u64(0)
	for frame in 0 .. 40 {
		mut g := RendererRandom{}
		canvas.begin_scene()
		renderer_test_draw(mut g, mut canvas, &fonts[0], image, 80)
		canvas.end_scene()
		bytes := desktop_gfx_device.statistics().scratch_bytes
		if frame == 0 {
			first = bytes
		}
		assert bytes == first && bytes > 0
	}
	canvas.release()
	desktop_gfx_close()
	desktop_select_renderer(.software, false)
}

// The pointer and everything else outside a scene is drawn at once.
fn test_drawing_outside_a_scene_is_immediate() {
	desktop_gfx_close()
	desktop_gfx_use(gfx.recording_device())
	mut canvas := new_screen_canvas(64, 64, 64, 64, 1)
	canvas.clear(0x102030)
	assert canvas.logical_pixel(3, 3) & 0xffffff == 0x102030
	canvas.blend_pixel(3, 3, 0xffffff, 255)
	assert unsafe { canvas.pixels[3 * canvas.stride + 3] } & 0xffffff == 0xffffff
	canvas.begin_scene()
	canvas.fill_rect(0, 0, 8, 8, 0x445566)
	canvas.blend_pixel(1, 1, 0x00ff00, 255)
	assert unsafe { canvas.pixels[0] } & 0xffffff == 0x102030
	assert canvas.logical_pixel(0, 0) & 0xffffff == 0x445566
	assert canvas.logical_pixel(1, 1) & 0xffffff == 0x00ff00
	// Another canvas of the process is not the screen's.
	mut other := new_canvas(16, 16)
	other.clear(0x0000ff)
	other.blend_pixel(2, 2, 0xff0000, 255)
	assert unsafe { other.pixels[2 * other.stride + 2] } & 0xffffff == 0xff0000
	canvas.end_scene()
	canvas.release()
	desktop_gfx_close()
	desktop_select_renderer(.software, false)
}

// A choice made in Settings moves the running desktop to the other device; the
// one that needs another executable waits for the next start.
fn test_a_choice_is_applied_to_the_running_desktop() {
	renderer_write_attempts(0)
	desktop_gfx_close()
	desktop_gfx_use(gfx.recording_device())
	desktop_renderer.choice = .automatic
	desktop_renderer.active = .gfx
	mut d := Desktop{
		canvas: new_screen_canvas(220, 160, 440, 320, 2)
	}
	assert d.canvas.gpu_address != 0
	d.dirty = false
	d.apply_renderer()
	assert !d.dirty && d.canvas.gpu_address != 0

	d.settings.renderer = .mesa
	d.apply_renderer()
	assert desktop_renderer.waiting && d.canvas.gpu_address != 0 && !d.dirty
	assert desktop_renderer.active == .gfx

	renderer_begin_attempt(.gfx)
	d.settings.renderer = .software
	d.cursor_backing.box = DamageRect{
		w:     4
		h:     4
		valid: true
	}
	d.apply_renderer()
	assert desktop_renderer.active == .software && !desktop_renderer.waiting
	assert d.canvas.gpu_address == 0 && d.canvas.pixels != unsafe { nil }
	assert d.canvas.width == 220 && d.canvas.physical_height == 320 && d.canvas.scale == 2
	assert d.dirty && !d.cursor_backing.box.valid
	// Asking again forgets what did not survive.
	assert renderer_failed_attempts() == 0
	d.canvas.begin_scene()
	assert !desktop_gfx_recording
	d.canvas.fill_rect(0, 0, 220, 160, 0x123456)
	d.canvas.end_scene()
	assert d.canvas.logical_pixel(100, 100) & 0xffffff == 0x123456

	// A GPU that is not there leaves the CPU drawing and says why.
	d.settings.renderer = .gfx
	d.apply_renderer()
	assert desktop_renderer.choice == .gfx && desktop_renderer.active == .software
	assert desktop_renderer.problem != ''
	d.canvas.release()
	desktop_select_renderer(.software, false)
}
