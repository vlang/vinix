// Copyright (c) 2026 Alexander Medvednikov. All rights reserved.
// Use of this source code is governed by a GPL v2 license
// that can be found in the LICENSE file.

// SPDX-License-Identifier: GPL-2.0-or-later
// The desktop draws through gfx, Vinix's own graphics API (gfx/README.md):
// one device and one command buffer for the whole process.
//
// Without a GPU each canvas primitive records its rectangles, patches, glyphs
// and window surfaces and commits before returning.
//
// With one -- an Apple GPU driven by gfx itself, or any GPU through Mesa (see
// renderer.v) -- the screen's canvas is memory the GPU and the CPU share, and a
// frame's scene is recorded whole and drawn by the GPU at its end. What the
// desktop works out a pixel at a time, such as rounded corners and icons, is
// collected into small images with their own coverage, which are recorded like
// everything else. Code that reads the canvas in the middle of a frame, or
// writes it itself, calls sync() first. Everything before and after the scene,
// the pointer above all, is drawn at once as without a GPU.
module main

import gfx

__global desktop_gfx_device = &gfx.Device(unsafe { nil })
__global desktop_gfx_commands = &gfx.CommandBuffer(unsafe { nil })
// Between begin_scene and end_scene of a canvas a GPU draws.
__global desktop_gfx_recording = false
__global desktop_patches [desktop_patch_slots]CanvasPatch
__global desktop_patches_open = 0
// The canvas of the scene being recorded.
__global desktop_screen_canvas = Canvas{}

// desktop_gfx is the desktop's command buffer, opening the device on first
// use. What is collected pixel by pixel is recorded before anything that
// follows it.
fn desktop_gfx() &gfx.CommandBuffer {
	if desktop_gfx_commands == unsafe { nil } {
		desktop_gfx_open()
	}
	if desktop_patches_open > 0 {
		desktop_close_patches()
	}
	return desktop_gfx_commands
}

// desktop_gfx_name is the device the desktop draws with, for the log.
fn desktop_gfx_name() string {
	desktop_gfx()
	return desktop_gfx_device.info.name
}

// desktop_gfx_run commits what has been recorded, unless it is part of a scene
// being recorded for the GPU. Every command the desktop records is valid by
// construction; a rejected one is a bug worth a line.
fn desktop_gfx_run(mut commands gfx.CommandBuffer) {
	if desktop_gfx_recording {
		return
	}
	commands.commit() or { eprintln('vinix-desktop: ${err.msg()}') }
}

// ── The screen's canvas ────────────────────────────────────────────

// new_screen_canvas is the canvas the desktop composes the screen in: in the
// GPU's memory when there is one that draws.
fn new_screen_canvas(width int, height int, physical_width int, physical_height int, scale int) Canvas {
	desktop_gfx()
	if desktop_gfx_device.info.gpu_execution {
		if texture := desktop_gfx_device.new_texture(physical_width, physical_height, .xrgb8888) {
			return Canvas{
				width:           width
				height:          height
				physical_width:  physical_width
				physical_height: physical_height
				scale:           scale
				stride:          texture.stride
				pixels:          unsafe { &u32(texture.data) }
				gpu_address:     texture.gpu_address
				gpu_texture:     texture
				clip:            Clip{
					w: width
					h: height
				}
			}
		} else {
			eprintln('vinix-desktop: no GPU memory for the screen: ${err.msg()}')
			desktop_gfx_use_cpu()
		}
	}
	return new_scaled_canvas(width, height, physical_width, physical_height, scale)
}

// release gives a canvas's pixels back.
fn (mut c Canvas) release() {
	if c.gpu_texture != unsafe { nil } {
		mut texture := c.gpu_texture
		desktop_gfx_device.free_texture(mut texture)
		c.gpu_texture = unsafe { nil }
		c.gpu_address = 0
	} else if c.pixels != unsafe { nil } {
		unsafe { free(voidptr(c.pixels)) }
	}
	c.pixels = unsafe { nil }
}

// begin_scene starts recording a scene when a GPU draws this canvas.
fn (c &Canvas) begin_scene() {
	desktop_gfx_recording = c.gpu_address != 0 && !desktop_gfx_device.is_lost()
	if desktop_gfx_recording {
		desktop_screen_canvas = *c
	}
}

// end_scene draws what has been recorded and waits for it.
fn (c &Canvas) end_scene() {
	if !desktop_gfx_recording {
		return
	}
	mut commands := desktop_gfx()
	desktop_gfx_recording = false
	desktop_gfx_run(mut commands)
	renderer_scene_drawn()
}

// sync draws what has been recorded so far, for code that reads or writes the
// canvas's pixels itself.
fn (c &Canvas) sync() {
	if desktop_gfx_recording && c.gpu_address != 0 {
		mut commands := desktop_gfx()
		commands.flush()
	}
}

@[inline]
fn (c &Canvas) is_recording() bool {
	return desktop_gfx_recording && c.gpu_address != 0
}

// ── Pixels worked out one at a time ────────────────────────────────

const desktop_patch_bits = 5
const desktop_patch_side = 1 << desktop_patch_bits
const desktop_patch_slots = 32

// CanvasPatch collects the pixels of one 32x32 square of the canvas, each a
// color and its coverage, until something else is drawn or a pixel comes up a
// second time.
struct CanvasPatch {
mut:
	column  int
	row     int
	open    bool
	texture gfx.Texture
	// One bit per pixel given so far.
	given [desktop_patch_side]u32
	left  int
	right int
	top   int
	below int
}

// record_block records one logical pixel.
fn (c &Canvas) record_block(x int, y int, color u32, a u32) {
	for offset_y in 0 .. c.scale {
		for offset_x in 0 .. c.scale {
			if x + offset_x < c.physical_width && y + offset_y < c.physical_height {
				c.record_pixel(x + offset_x, y + offset_y, color, a)
			}
		}
	}
}

fn (c &Canvas) record_pixel(x int, y int, color u32, a u32) {
	if a == 0 {
		return
	}
	column := x >> desktop_patch_bits
	row := y >> desktop_patch_bits
	// Neighbouring squares, in both directions, use different slots.
	mut patch := unsafe { &desktop_patches[(column + row * 7) & (desktop_patch_slots - 1)] }
	px := x & (desktop_patch_side - 1)
	py := y & (desktop_patch_side - 1)
	if patch.open && (patch.column != column || patch.row != row
		|| patch.given[py] & (u32(1) << u32(px)) != 0) {
		c.close_patch(mut patch)
	}
	if !patch.open {
		texture := desktop_gfx_commands.scratch(desktop_patch_side, desktop_patch_side, .xrgb8888) or {
			// No scratch memory left: this pixel is drawn by the CPU, after
			// everything before it.
			c.sync()
			unsafe {
				c.pixels[y * c.stride + x] = blend(c.pixels[y * c.stride + x], color, a)
			}
			return
		}
		patch.open = true
		patch.column = column
		patch.row = row
		patch.texture = texture
		patch.left = px
		patch.right = px
		patch.top = py
		patch.below = py
		unsafe { vmemset(&patch.given[0], 0, desktop_patch_side * 4) }
		desktop_patches_open++
	}
	patch.given[py] |= u32(1) << u32(px)
	if px < patch.left {
		patch.left = px
	}
	if px > patch.right {
		patch.right = px
	}
	if py < patch.top {
		patch.top = py
	}
	if py > patch.below {
		patch.below = py
	}
	unsafe {
		(&u32(patch.texture.data))[py * desktop_patch_side + px] = color & 0x00ffffff | (if a > 255 {
			u32(255)
		} else {
			a
		}) << 24
	}
}

// close_patch records a patch. The pixels of its box nobody gave have no
// coverage.
fn (c &Canvas) close_patch(mut patch CanvasPatch) {
	pixels := unsafe { &u32(patch.texture.data) }
	for py in patch.top .. patch.below + 1 {
		given := patch.given[py]
		for px in patch.left .. patch.right + 1 {
			if given & (u32(1) << u32(px)) == 0 {
				unsafe {
					pixels[py * desktop_patch_side + px] = 0
				}
			}
		}
	}
	patch.open = false
	desktop_patches_open--
	target := c.texture()
	desktop_gfx_commands.image(&patch.texture, gfx.Rect{patch.left, patch.top, patch.right + 1 - patch.left, patch.below +
		1 - patch.top}, &target, patch.column * desktop_patch_side + patch.left, patch.row * desktop_patch_side +
		patch.top)
}

// desktop_close_patches records every patch. There is one screen, and only its
// canvas is recorded.
fn desktop_close_patches() {
	for i in 0 .. desktop_patch_slots {
		mut patch := unsafe { &desktop_patches[i] }
		if patch.open {
			desktop_screen_canvas.close_patch(mut patch)
		}
	}
}

// ── Drawing ────────────────────────────────────────────────────────

// texture describes the canvas's backing pixels to gfx.
@[inline]
fn (c &Canvas) texture() gfx.Texture {
	return gfx.view(c.pixels, c.gpu_address, c.physical_width, c.physical_height, c.stride, .xrgb8888)
}

// physical_clip is the clip rectangle on the backing pixel grid.
@[inline]
fn (c &Canvas) physical_clip() gfx.Rect {
	return gfx.Rect{c.clip.x * c.scale, c.clip.y * c.scale, c.clip.w * c.scale, c.clip.h * c.scale}
}

// physical_rect_is_plain reports that a backing-pixel rectangle is inside the
// clip and clear of its rounded corners, which is blend_physical_pixel's
// coverage test passing at 255 for every pixel of it.
fn (c &Canvas) physical_rect_is_plain(r gfx.Rect) bool {
	clip := c.physical_clip()
	if r.x < clip.x || r.y < clip.y || r.x + r.w > clip.x + clip.w || r.y + r.h > clip.y + clip.h {
		return false
	}
	if c.clip.mask_radius == 0 {
		return true
	}
	radius := c.clip.mask_radius * c.scale
	mask_x := c.clip.mask_x * c.scale
	mask_y := c.clip.mask_y * c.scale
	mask_w := c.clip.mask_w * c.scale
	mask_h := c.clip.mask_h * c.scale
	inside_columns := r.x >= mask_x + radius && r.x + r.w <= mask_x + mask_w - radius
	inside_rows := r.y >= mask_y + radius && r.y + r.h <= mask_y + mask_h - radius
	return inside_columns || inside_rows
}

// copy_surface_rows puts rows [first, first + count) of an unscaled window
// surface at logical (x, y + first) on the canvas, expanded onto the backing
// grid and with the surface's unused byte cleared. The rows must be plain.
fn (mut c Canvas) copy_surface_rows(surface &gfx.Texture, x int, y int, width int, first int, count int) {
	if count <= 0 {
		return
	}
	mut commands := desktop_gfx()
	target := c.texture()
	from := gfx.Rect{0, first, width, count}
	if c.scale == 1 {
		commands.copy_opaque(surface, from, &target, x, y + first)
	} else {
		commands.scale_opaque(surface, from, &target, gfx.Rect{x * c.scale, (y + first) * c.scale, width * c.scale, count * c.scale}, .nearest)
	}
	desktop_gfx_run(mut commands)
}

// bilinear_surface_rows scales a whole surface onto a width x height window
// at (x, y) of a 1x canvas, writing only rows [first, first + count) of it.
// Those rows must be plain.
fn (mut c Canvas) bilinear_surface_rows(surface &gfx.Texture, x int, y int, width int, height int,
	first int, count int) {
	if count <= 0 {
		return
	}
	mut commands := desktop_gfx()
	target := c.texture()
	commands.set_scissor(gfx.Rect{x, y + first, width, count})
	commands.scale(surface, surface.bounds(), &target, gfx.Rect{x, y, width, height}, .bilinear)
	commands.clear_scissor()
	desktop_gfx_run(mut commands)
}
