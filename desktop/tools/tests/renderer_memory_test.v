// SPDX-License-Identifier: GPL-2.0-or-later
// What the choice of renderer keeps: nothing for a frame recorded for a GPU,
// and nothing for a look at Settings' Graphics page.
@[has_globals]
module main

import gfx
import ui2

#include "heap_tracker.h"

fn C.vinix_heap_begin()
fn C.vinix_heap_end() usize

const renderer_memory_statuses = [
	'auto\ngfx\nApple G13G (M1)\ninstalled\ncurrent\n\n',
	'mesa\nsoftware\nCPU\ninstalled\nwaiting\n\n',
	'gfx\nsoftware\nCPU\nmissing\ncurrent\nthe GPU did not finish a batch in 2000 ms\n',
]!

__global renderer_memory_at = 0

fn renderer_memory_read() RendererStatus {
	renderer_memory_at++
	return parse_renderer_status(renderer_memory_statuses[(renderer_memory_at / 3) % 3])
}

fn renderer_memory_frames(mut app SettingsApp, count int) {
	for _ in 0 .. count {
		begin_frame_elements()
		app.graphics_initialized = false
		tree := app.build(ui2.rect(0, 0, 696, 410)) or { panic(err) }
		free_tree(tree)
	}
}

fn test_graphics_page_keeps_nothing() {
	app_compositor_extended = app_extended
	mut desktop := Desktop{}
	mut app := &SettingsApp{
		desktop:       &desktop
		category:      .graphics
		graphics_read: renderer_memory_read
	}
	renderer_memory_frames(mut app, 30)
	C.vinix_heap_begin()
	renderer_memory_frames(mut app, 60)
	// The status shown is replaced, never added to: what is live now is the
	// last one read, where the one before it was when tracking began.
	kept := C.vinix_heap_end()
	assert kept < 128, '${kept} bytes'
	C.vinix_heap_begin()
	renderer_memory_frames(mut app, 600)
	again := C.vinix_heap_end()
	assert again < 128, '${again} bytes'
}

fn renderer_memory_scene(mut c Canvas, font &FontFace, image []u32) {
	c.begin_scene()
	c.fill_rect(0, 0, 220, 160, 0x203040)
	c.drop_shadow_behind(20, 20, 120, 90, 10, 7, 120)
	c.fill_round_rect(20, 20, 120, 90, 10, 0xffffff)
	c.stroke_round_rect(20, 20, 120, 90, 10, 0x808080, 200)
	c.draw_text(font, 30, 40, 'Recorded for a GPU', 0x101010)
	c.copy_logical_patch(image, 60, 60, 40, 30)
	c.fill_circle(150, 50, 18, 0x00ff80)
	c.fill_rect(0, 0, 10, 10, c.logical_pixel(100, 100))
	c.end_scene()
}

fn test_recorded_frames_keep_nothing() {
	desktop_gfx_close()
	desktop_gfx_use(gfx.recording_device())
	fonts := load_fonts_for_scale(2)
	image := []u32{len: 40 * 30, init: u32(index)}
	mut canvas := new_screen_canvas(220, 160, 440, 320, 2)
	for _ in 0 .. 5 {
		renderer_memory_scene(mut canvas, &fonts[0], image)
	}
	C.vinix_heap_begin()
	for _ in 0 .. 200 {
		renderer_memory_scene(mut canvas, &fonts[0], image)
	}
	assert C.vinix_heap_end() == 0
	canvas.release()
}
