// Copyright (c) 2026 Alexander Medvednikov. All rights reserved.
// Use of this source code is governed by a GPL v2 license
// that can be found in the LICENSE file.

// SPDX-License-Identifier: GPL-2.0-or-later
// The desktop draws through gfx, Vinix's own graphics API (gfx/README.md):
// one device and one command buffer for the whole process. Canvas primitives
// record their rectangles, patches, glyphs and window surfaces into it and
// commit before returning, so the per-pixel paths that still write the
// canvas directly always see finished pixels.
module main

import gfx

__global desktop_gfx_device = &gfx.Device(unsafe { nil })
__global desktop_gfx_commands = &gfx.CommandBuffer(unsafe { nil })

// desktop_gfx is the desktop's command buffer, opening the device on first
// use. VINIX_GFX=agx selects the Apple GPU backend; the CPU is the default.
fn desktop_gfx() &gfx.CommandBuffer {
	if desktop_gfx_commands == unsafe { nil } {
		desktop_gfx_device = gfx.open()
		desktop_gfx_commands = desktop_gfx_device.new_command_buffer()
	}
	return desktop_gfx_commands
}

// desktop_gfx_name is the device the desktop draws with, for the log.
fn desktop_gfx_name() string {
	desktop_gfx()
	return desktop_gfx_device.info.name
}

// desktop_gfx_run commits what has been recorded. Every command the desktop
// records is valid by construction; a rejected one is a bug worth a line.
fn desktop_gfx_run(mut commands gfx.CommandBuffer) {
	commands.commit() or { eprintln('vinix-desktop: ${err.msg()}') }
}

// texture describes the canvas's backing pixels to gfx.
@[inline]
fn (c &Canvas) texture() gfx.Texture {
	return gfx.wrap(c.pixels, c.physical_width, c.physical_height, c.stride, .xrgb8888)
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
