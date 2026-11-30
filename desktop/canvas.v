// Copyright (c) 2026 Alexander Medvednikov. All rights reserved.
// Use of this source code is governed by a GPL v2 license
// that can be found in the LICENSE file.

// SPDX-License-Identifier: GPL-2.0-or-later
// The renderer. Everything the desktop puts on screen goes through these
// primitives. Rectangles, image patches, glyphs and window surfaces are
// recorded into gfx, Vinix's graphics API (canvas_gfx.v); rounded corners,
// anti-aliased shapes and shadows are still worked out a pixel at a time.
//
// Colors are 0xRRGGBB. The canvas is a back buffer; a frame is composed in
// full and then handed to Framebuffer.present, so a half-drawn window is never
// visible.
module main

import gfx
import math

// Clip is what a drawing call is allowed to touch: a rectangle, plus an
// optional rounded mask. The two are separate because a window is a rounded
// rectangle whose children are clipped by *its* corners while their own
// rectangles keep trimming the area further in — one rounded shape and one
// rectangle is everything this compositor nests.
struct Clip {
mut:
	x int
	y int
	w int
	h int
	// Rounded mask; mask_radius == 0 means there is none.
	mask_x      int
	mask_y      int
	mask_w      int
	mask_h      int
	mask_radius int
}

struct Canvas {
mut:
	// width and height stay in logical desktop coordinates. The backing store
	// is allowed to be denser, so HiDPI text can be rasterised at the panel's
	// native resolution without changing any window geometry or hit targets.
	width           int
	height          int
	physical_width  int
	physical_height int
	scale           int = 1
	stride          int
	pixels          &u32 = unsafe { nil }
	clip            Clip
	// Where the GPU sees the pixels, when one draws this canvas; see
	// canvas_gfx.v. An application's own canvas has none.
	gpu_address u64
	gpu_texture &gfx.Texture = unsafe { nil }
}

fn new_canvas(width int, height int) Canvas {
	return new_scaled_canvas(width, height, width, height, 1)
}

fn new_scaled_canvas(width int, height int, physical_width int, physical_height int,
	scale int) Canvas {
	pixels := unsafe { &u32(malloc(physical_width * physical_height * 4)) }
	return Canvas{
		width:           width
		height:          height
		physical_width:  physical_width
		physical_height: physical_height
		scale:           scale
		stride:          physical_width
		pixels:          pixels
		clip:            Clip{
			x: 0
			y: 0
			w: width
			h: height
		}
	}
}

// blend mixes `src` over `dst` at coverage `a` (0..255). The doubled shift is
// the usual approximation of a divide by 255 and is exact at both ends, so a
// fully covered pixel is the source color untouched.
@[inline]
fn blend(dst u32, src u32, a u32) u32 {
	if a == 0 {
		return dst
	}
	if a >= 255 {
		return src
	}
	inv := 255 - a
	rb := (src & 0xff00ff) * a + (dst & 0xff00ff) * inv + 0x800080
	g := (src & 0x00ff00) * a + (dst & 0x00ff00) * inv + 0x008000
	return ((rb + ((rb >> 8) & 0xff00ff)) >> 8) & 0xff00ff | ((g + ((g >> 8) & 0x00ff00)) >> 8) & 0x00ff00
}

// mix interpolates between two opaque colors, for gradients and hover shades.
@[inline]
fn mix(a u32, b u32, t u32) u32 {
	return blend(a, b, t)
}

// corner_coverage is the fraction of a pixel inside a disc of radius `r`
// centred at (cx, cy). Sampling the pixel centre and taking the distance to
// the arc gives a one pixel wide ramp, which is all a small radius needs to
// stop looking like a staircase.
@[inline]
fn corner_coverage(px f64, py f64, cx f64, cy f64, r f64) u32 {
	dx := px - cx
	dy := py - cy
	d := math.sqrt(dx * dx + dy * dy)
	edge := r - d + 0.5
	if edge <= 0 {
		return 0
	}
	if edge >= 1 {
		return 255
	}
	return u32(edge * 255)
}

// ── Clipping ───────────────────────────────────────────────────────

// push_clip_rect narrows the drawable area and returns the previous clip so
// the caller can restore it.
fn (mut c Canvas) push_clip_rect(x int, y int, w int, h int) Clip {
	saved := c.clip
	left := if x > c.clip.x { x } else { c.clip.x }
	top := if y > c.clip.y { y } else { c.clip.y }
	mut right := x + w
	if c.clip.x + c.clip.w < right {
		right = c.clip.x + c.clip.w
	}
	mut bottom := y + h
	if c.clip.y + c.clip.h < bottom {
		bottom = c.clip.y + c.clip.h
	}
	c.clip.x = left
	c.clip.y = top
	c.clip.w = if right > left { right - left } else { 0 }
	c.clip.h = if bottom > top { bottom - top } else { 0 }
	return saved
}

// push_clip_round_rect narrows the area and installs the rounded mask. A
// window sets it once; everything drawn inside then stops at its corners.
fn (mut c Canvas) push_clip_round_rect(x int, y int, w int, h int, radius int) Clip {
	saved := c.push_clip_rect(x, y, w, h)
	if radius > 0 {
		c.clip.mask_x = x
		c.clip.mask_y = y
		c.clip.mask_w = w
		c.clip.mask_h = h
		c.clip.mask_radius = radius
	}
	return saved
}

fn (mut c Canvas) restore_clip(saved Clip) {
	c.clip = saved
}

@[inline]
fn (c &Canvas) clip_coverage(x int, y int) u32 {
	if x < c.clip.x || y < c.clip.y || x >= c.clip.x + c.clip.w || y >= c.clip.y + c.clip.h {
		return 0
	}
	r := c.clip.mask_radius
	if r == 0 {
		return 255
	}
	mut cx := 0
	if x < c.clip.mask_x + r {
		cx = c.clip.mask_x + r
	} else if x >= c.clip.mask_x + c.clip.mask_w - r {
		cx = c.clip.mask_x + c.clip.mask_w - r
	} else {
		return 255
	}
	mut cy := 0
	if y < c.clip.mask_y + r {
		cy = c.clip.mask_y + r
	} else if y >= c.clip.mask_y + c.clip.mask_h - r {
		cy = c.clip.mask_y + c.clip.mask_h - r
	} else {
		return 255
	}
	return corner_coverage(f64(x) + 0.5, f64(y) + 0.5, f64(cx), f64(cy), f64(r))
}

// clip_is_plain reports that a rectangle lies wholly inside the clip and clear
// of any rounded corner, so it can be filled without a per-pixel test.
@[inline]
fn (c &Canvas) clip_is_plain(x int, y int, w int, h int) bool {
	if x < c.clip.x || y < c.clip.y || x + w > c.clip.x + c.clip.w
		|| y + h > c.clip.y + c.clip.h {
		return false
	}
	r := c.clip.mask_radius
	if r == 0 {
		return true
	}
	// Clear of the corners when the span is inside the mask's middle cross.
	inside_columns := x >= c.clip.mask_x + r && x + w <= c.clip.mask_x + c.clip.mask_w - r
	inside_rows := y >= c.clip.mask_y + r && y + h <= c.clip.mask_y + c.clip.mask_h - r
	return inside_columns || inside_rows
}

// ── Primitives ─────────────────────────────────────────────────────

@[inline]
fn (mut c Canvas) blend_pixel(x int, y int, color u32, coverage u32) {
	if coverage == 0 {
		return
	}
	clip := c.clip_coverage(x, y)
	if clip == 0 {
		return
	}
	a := if clip == 255 { coverage } else { coverage * clip / 255 }
	if c.is_recording() {
		c.record_block(x * c.scale, y * c.scale, color, a)
		return
	}
	physical_x := x * c.scale
	physical_y := y * c.scale
	for offset_y := 0; offset_y < c.scale && physical_y + offset_y < c.physical_height; offset_y++ {
		row := (physical_y + offset_y) * c.stride
		for offset_x := 0; offset_x < c.scale && physical_x + offset_x < c.physical_width; offset_x++ {
			unsafe {
				idx := row + physical_x + offset_x
				c.pixels[idx] = blend(c.pixels[idx], color, a)
			}
		}
	}
}

// blend_pixel_now writes the canvas itself even while a frame is recorded, for
// code that has synced and draws every pixel of an area.
fn (mut c Canvas) blend_pixel_now(x int, y int, color u32, coverage u32) {
	clip := c.clip_coverage(x, y)
	a := if clip == 255 { coverage } else { coverage * clip / 255 }
	if a == 0 {
		return
	}
	for offset_y in 0 .. c.scale {
		for offset_x in 0 .. c.scale {
			physical_x := x * c.scale + offset_x
			physical_y := y * c.scale + offset_y
			if physical_x < c.physical_width && physical_y < c.physical_height {
				unsafe {
					index := physical_y * c.stride + physical_x
					c.pixels[index] = blend(c.pixels[index], color, a)
				}
			}
		}
	}
}

// blend_physical_pixel is used by assets that have a native HiDPI raster,
// notably the 2x font atlases. Clips are still declared in logical units, but
// their edges and rounded masks are evaluated on the physical pixel grid.
@[inline]
fn (mut c Canvas) blend_physical_pixel(x int, y int, color u32, coverage u32) {
	if coverage == 0 || x < 0 || y < 0 || x >= c.physical_width || y >= c.physical_height {
		return
	}
	clip_x := c.clip.x * c.scale
	clip_y := c.clip.y * c.scale
	clip_w := c.clip.w * c.scale
	clip_h := c.clip.h * c.scale
	if x < clip_x || y < clip_y || x >= clip_x + clip_w || y >= clip_y + clip_h {
		return
	}

	mut clip := u32(255)
	if c.clip.mask_radius > 0 {
		mask_x := c.clip.mask_x * c.scale
		mask_y := c.clip.mask_y * c.scale
		mask_w := c.clip.mask_w * c.scale
		mask_h := c.clip.mask_h * c.scale
		radius := c.clip.mask_radius * c.scale
		mut center_x := 0
		mut center_y := 0
		mut in_corner := true
		if x < mask_x + radius {
			center_x = mask_x + radius
		} else if x >= mask_x + mask_w - radius {
			center_x = mask_x + mask_w - radius
		} else {
			in_corner = false
		}
		if y < mask_y + radius {
			center_y = mask_y + radius
		} else if y >= mask_y + mask_h - radius {
			center_y = mask_y + mask_h - radius
		} else {
			in_corner = false
		}
		if in_corner {
			clip = corner_coverage(f64(x) + 0.5, f64(y) + 0.5, f64(center_x), f64(center_y), f64(radius))
		}
	}
	if clip == 0 {
		return
	}
	a := if clip == 255 { coverage } else { coverage * clip / 255 }
	if c.is_recording() {
		c.record_pixel(x, y, color, a)
		return
	}
	unsafe {
		index := y * c.stride + x
		c.pixels[index] = blend(c.pixels[index], color, a)
	}
}

@[inline]
fn (c &Canvas) logical_pixel(x int, y int) u32 {
	c.sync()
	return unsafe { c.pixels[y * c.scale * c.stride + x * c.scale] }
}

fn (mut c Canvas) clear(color u32) {
	mut commands := desktop_gfx()
	// The whole backing store, the padding at the end of each row included.
	whole := gfx.view(c.pixels, c.gpu_address, c.stride, c.physical_height, c.stride, .xrgb8888)
	commands.fill(&whole, whole.bounds(), color)
	desktop_gfx_run(mut commands)
}

// copy_logical_pixels expands a cached logical image onto the backing pixel
// grid. Wallpaper generation therefore stays cheap while the text drawn over
// it can use the full native-resolution canvas.
fn (mut c Canvas) copy_logical_pixels(source []u32) {
	c.copy_logical_patch(source, 0, 0, c.width, c.height)
}

// copy_logical_patch copies a logical image of w x h pixels whose top-left
// corner is at (x, y), within the clip.
fn (mut c Canvas) copy_logical_patch(source []u32, x int, y int, w int, h int) {
	if source.len < w * h {
		return
	}
	image := gfx.wrap(source.data, w, h, w, .xrgb8888)
	c.copy_logical_image(&image, x, y)
}

// copy_logical_image is copy_logical_patch for an image gfx already knows,
// such as one kept in the GPU's memory.
fn (mut c Canvas) copy_logical_image(image &gfx.Texture, x int, y int) {
	w := image.width
	h := image.height
	mut x0 := if c.clip.x > x { c.clip.x } else { x }
	mut y0 := if c.clip.y > y { c.clip.y } else { y }
	x1 := if c.clip.x + c.clip.w < x + w { c.clip.x + c.clip.w } else { x + w }
	y1 := if c.clip.y + c.clip.h < y + h { c.clip.y + c.clip.h } else { y + h }
	if x0 < 0 {
		x0 = 0
	}
	if y0 < 0 {
		y0 = 0
	}
	if x1 <= x0 || y1 <= y0 {
		return
	}
	mut commands := desktop_gfx()
	target := c.texture()
	scale := c.scale
	commands.set_scissor(gfx.Rect{x0 * scale, y0 * scale, (x1 - x0) * scale, (y1 - y0) * scale})
	if scale == 1 {
		commands.copy(image, image.bounds(), &target, x, y)
	} else {
		// Each logical pixel becomes a scale x scale block of backing pixels.
		commands.scale(image, image.bounds(), &target, gfx.Rect{x * scale, y * scale, w * scale, h * scale},
			.nearest)
	}
	commands.clear_scissor()
	desktop_gfx_run(mut commands)
}

// fill_logical_rows paints each logical row of the clip in its own colour,
// which is all a gradient backdrop is.
fn (mut c Canvas) fill_logical_rows(colors []u32) {
	x0 := if c.clip.x > 0 { c.clip.x } else { 0 }
	y0 := if c.clip.y > 0 { c.clip.y } else { 0 }
	x1 := if c.clip.x + c.clip.w < c.width { c.clip.x + c.clip.w } else { c.width }
	mut y1 := if c.clip.y + c.clip.h < c.height { c.clip.y + c.clip.h } else { c.height }
	if y1 > colors.len {
		y1 = colors.len
	}
	if x1 <= x0 || y1 <= y0 {
		return
	}
	mut commands := desktop_gfx()
	target := c.texture()
	if c.is_recording() {
		// One command for a GPU: the colours are an image one pixel wide.
		column := gfx.wrap(colors.data, 1, colors.len, 1, .xrgb8888)
		commands.set_scissor(gfx.Rect{x0 * c.scale, y0 * c.scale, (x1 - x0) * c.scale, (y1 - y0) * c.scale})
		commands.scale(&column, column.bounds(), &target, gfx.Rect{0, 0, c.width * c.scale, colors.len * c.scale},
			.nearest)
		commands.clear_scissor()
		return
	}
	for ly := y0; ly < y1; ly++ {
		commands.fill(&target, gfx.Rect{x0 * c.scale, ly * c.scale, (x1 - x0) * c.scale, c.scale},
			colors[ly])
	}
	desktop_gfx_run(mut commands)
}

fn (mut c Canvas) fill_rect(x int, y int, w int, h int, color u32) {
	c.blend_rect(x, y, w, h, color, 255)
}

fn (mut c Canvas) blend_rect(x int, y int, w int, h int, color u32, alpha u32) {
	if w <= 0 || h <= 0 || alpha == 0 {
		return
	}
	x0 := if x > c.clip.x { x } else { c.clip.x }
	y0 := if y > c.clip.y { y } else { c.clip.y }
	mut x1 := x + w
	mut y1 := y + h
	if x1 > c.clip.x + c.clip.w {
		x1 = c.clip.x + c.clip.w
	}
	if y1 > c.clip.y + c.clip.h {
		y1 = c.clip.y + c.clip.h
	}
	if x1 <= x0 || y1 <= y0 {
		return
	}
	r := c.clip.mask_radius
	if r == 0 || c.clip_is_plain(x0, y0, x1 - x0, y1 - y0) {
		c.fill_area(x0, y0, x1, y1, color, alpha)
		return
	}

	// A rounded clip differs from its rectangle only in the four corner
	// squares. Everything else is filled as plain spans, so a window's title
	// bar or body -- which reach its corners -- is not blended a pixel at a
	// time through the corner test.
	top := c.clip.mask_y + r
	bottom := c.clip.mask_y + c.clip.mask_h - r
	left := c.clip.mask_x + r
	right := c.clip.mask_x + c.clip.mask_w - r
	middle_y0 := if y0 > top { y0 } else { top }
	middle_y1 := if y1 < bottom { y1 } else { bottom }
	if middle_y1 > middle_y0 {
		c.fill_area(x0, middle_y0, x1, middle_y1, color, alpha)
	}
	span_x0 := if x0 > left { x0 } else { left }
	span_x1 := if x1 < right { x1 } else { right }
	for py := y0; py < y1; py++ {
		if py >= top && py < bottom {
			continue
		}
		if span_x1 > span_x0 {
			c.fill_area(span_x0, py, span_x1, py + 1, color, alpha)
		}
		corner_x1 := if x1 < left { x1 } else { left }
		for px := x0; px < corner_x1; px++ {
			c.blend_pixel(px, py, color, alpha)
		}
		// A radius over half the width leaves no middle: the corners meet.
		mut corner_x0 := if x0 > right { x0 } else { right }
		if corner_x0 < corner_x1 {
			corner_x0 = corner_x1
		}
		for px := corner_x0; px < x1; px++ {
			c.blend_pixel(px, py, color, alpha)
		}
	}
}

// fill_area blends a logical rectangle already known to lie inside the clip
// and clear of any rounded mask, on the physical pixel grid.
fn (mut c Canvas) fill_area(x0 int, y0 int, x1 int, y1 int, color u32, alpha u32) {
	if x1 <= x0 || y1 <= y0 {
		return
	}
	mut commands := desktop_gfx()
	target := c.texture()
	commands.blend_fill(&target, gfx.Rect{x0 * c.scale, y0 * c.scale, (x1 - x0) * c.scale, (y1 - y0) * c.scale},
		color, alpha)
	desktop_gfx_run(mut commands)
}

// vertical_gradient paints the wallpaper. The interpolation is per scanline,
// so the cost is one blend per row rather than per pixel.
fn (mut c Canvas) vertical_gradient(x int, y int, w int, h int, top u32, bottom u32) {
	if h <= 0 {
		return
	}
	for row := 0; row < h; row++ {
		c.fill_rect(x, y + row, w, 1, mix(top, bottom, u32(row * 255 / h)))
	}
}

// vertical_gradient_inclusive reaches both declared colours. Window chrome
// needs that exact contract because its first and last gradient rows were
// measured independently; wallpaper gradients use the half-open variant
// above so adjacent tiles would not repeat an endpoint.
fn (mut c Canvas) vertical_gradient_inclusive(x int, y int, w int, h int, top u32, bottom u32) {
	if h <= 0 {
		return
	}
	if h == 1 {
		c.fill_rect(x, y, w, 1, top)
		return
	}
	for row := 0; row < h; row++ {
		c.fill_rect(x, y + row, w, 1, mix(top, bottom, u32(row * 255 / (h - 1))))
	}
}

// fill_native_vertical_palette_round_rect draws a small control at the backing
// store's physical resolution. `rows` describes the measured 1x scanlines;
// denser displays interpolate between them instead of enlarging every source
// pixel into a square scale-by-scale block. This is the same reason the title
// bar's traffic lights have a native-resolution path below.
fn (mut c Canvas) fill_native_vertical_palette_round_rect(x int, y int, w int, h int,
	radius int, rows []u32) {
	if w <= 0 || h <= 0 || rows.len == 0 || c.scale <= 0 {
		return
	}
	physical_x := x * c.scale
	physical_y := y * c.scale
	physical_w := w * c.scale
	physical_h := h * c.scale
	mut physical_radius := radius * c.scale
	half := if physical_w < physical_h { physical_w / 2 } else { physical_h / 2 }
	if physical_radius > half {
		physical_radius = half
	}

	for offset_y := 0; offset_y < physical_h; offset_y++ {
		mut color := rows[0]
		if rows.len > 1 && physical_h > 1 {
			position := offset_y * (rows.len - 1)
			index := position / (physical_h - 1)
			if index >= rows.len - 1 {
				color = rows[rows.len - 1]
			} else {
				remainder := position % (physical_h - 1)
				color = mix(rows[index], rows[index + 1], u32(remainder * 255 / (physical_h - 1)))
			}
		}
		for offset_x := 0; offset_x < physical_w; offset_x++ {
			mut coverage := u32(255)
			if physical_radius > 0 {
				mut center_x := 0
				mut center_y := 0
				mut in_corner := true
				if offset_x < physical_radius {
					center_x = physical_radius
				} else if offset_x >= physical_w - physical_radius {
					center_x = physical_w - physical_radius
				} else {
					in_corner = false
				}
				if offset_y < physical_radius {
					center_y = physical_radius
				} else if offset_y >= physical_h - physical_radius {
					center_y = physical_h - physical_radius
				} else {
					in_corner = false
				}
				if in_corner {
					coverage = corner_coverage(f64(offset_x) + 0.5, f64(offset_y) + 0.5,
						f64(center_x), f64(center_y), f64(physical_radius))
				}
			}
			c.blend_physical_pixel(physical_x + offset_x, physical_y + offset_y, color,
				coverage)
		}
	}
}

// round_rect_coverage is how much of the pixel at (px, py) a rounded
// rectangle covers. Everything is in the same pixels, and the radius is at
// most half the shorter side.
@[inline]
fn round_rect_coverage(px int, py int, x int, y int, w int, h int, radius int) u32 {
	if w <= 0 || h <= 0 || px < x || py < y || px >= x + w || py >= y + h {
		return 0
	}
	if radius <= 0 {
		return 255
	}
	mut center_x := 0
	mut center_y := 0
	if px < x + radius {
		center_x = x + radius
	} else if px >= x + w - radius {
		center_x = x + w - radius
	} else {
		return 255
	}
	if py < y + radius {
		center_y = y + radius
	} else if py >= y + h - radius {
		center_y = y + h - radius
	} else {
		return 255
	}
	return corner_coverage(f64(px) + 0.5, f64(py) + 0.5, f64(center_x), f64(center_y),
		f64(radius))
}

// blend_native_round_ring blends the band between a rounded rectangle and
// the same shape inset by `width`, whose radius is smaller by as much. It is
// computed on the physical pixel grid, so a focus ring's corners stay smooth
// at HiDPI scale.
fn (mut c Canvas) blend_native_round_ring(x int, y int, w int, h int, radius int, width int,
	color u32, alpha u32) {
	if width <= 0 || c.scale <= 0 {
		return
	}
	c.blend_round_ring_band(x, y, w, h, radius, width * c.scale, color, alpha)
}

// blend_hairline_round_ring outlines a logical rounded rectangle one backing
// pixel wide, so a control's edge stays a hairline at 200%.
fn (mut c Canvas) blend_hairline_round_ring(x int, y int, w int, h int, radius int, color u32) {
	c.blend_round_ring_band(x, y, w, h, radius, 1, color, 255)
}

// blend_round_ring_band is blend_native_round_ring with the band given in
// backing pixels.
fn (mut c Canvas) blend_round_ring_band(x int, y int, w int, h int, radius int, band int,
	color u32, alpha u32) {
	if w <= 0 || h <= 0 || band <= 0 || alpha == 0 || c.scale <= 0 {
		return
	}
	outer_x := x * c.scale
	outer_y := y * c.scale
	outer_w := w * c.scale
	outer_h := h * c.scale
	half := if outer_w < outer_h { outer_w / 2 } else { outer_h / 2 }
	mut outer_radius := radius * c.scale
	if outer_radius > half {
		outer_radius = half
	}
	inner_x := outer_x + band
	inner_y := outer_y + band
	inner_w := outer_w - 2 * band
	inner_h := outer_h - 2 * band
	inner_half := if inner_w < inner_h { inner_w / 2 } else { inner_h / 2 }
	mut inner_radius := if outer_radius > band { outer_radius - band } else { 0 }
	if inner_radius > inner_half {
		inner_radius = if inner_half > 0 { inner_half } else { 0 }
	}
	for py := outer_y; py < outer_y + outer_h; py++ {
		// Between the inner shape's corners a row only crosses the band at
		// its two ends.
		straight := inner_w > 0 && py >= inner_y + inner_radius
			&& py < inner_y + inner_h - inner_radius
		mut px := outer_x
		for px < outer_x + outer_w {
			if straight && px == inner_x {
				px = inner_x + inner_w
				continue
			}
			outer := round_rect_coverage(px, py, outer_x, outer_y, outer_w, outer_h, outer_radius)
			inner := round_rect_coverage(px, py, inner_x, inner_y, inner_w, inner_h, inner_radius)
			if outer > inner {
				c.blend_physical_pixel(px, py, color, (outer - inner) * alpha / 255)
			}
			px++
		}
	}
}

// fill_round_rect draws the body as plain spans and only pays for coverage
// inside the four corner squares.
fn (mut c Canvas) fill_round_rect(x int, y int, w int, h int, radius int, color u32) {
	c.blend_round_rect(x, y, w, h, radius, color, 255)
}

// fill_round_rect_corners paints only the four corner squares of a rounded
// rectangle, for a shape whose middle something else covers.
fn (mut c Canvas) fill_round_rect_corners(x int, y int, w int, h int, radius int, color u32) {
	half := if w < h { w / 2 } else { h / 2 }
	r := if radius > half { half } else { radius }
	if r <= 0 {
		return
	}
	for corner in 0 .. 4 {
		corner_x := if corner & 1 == 0 { x } else { x + w - r }
		corner_y := if corner & 2 == 0 { y } else { y + h - r }
		if !c.clip_touches(corner_x, corner_y, r, r) {
			continue
		}
		saved := c.push_clip_rect(corner_x, corner_y, r, r)
		c.fill_round_rect(x, y, w, h, radius, color)
		c.restore_clip(saved)
	}
}

fn (mut c Canvas) blend_round_rect(x int, y int, w int, h int, radius int, color u32, alpha u32) {
	if w <= 0 || h <= 0 || alpha == 0 {
		return
	}
	mut r := radius
	half := if w < h { w / 2 } else { h / 2 }
	if r > half {
		r = half
	}
	if r <= 0 {
		c.blend_rect(x, y, w, h, color, alpha)
		return
	}

	c.blend_rect(x, y + r, w, h - 2 * r, color, alpha) // middle band
	c.blend_rect(x + r, y, w - 2 * r, r, color, alpha) // top band
	c.blend_rect(x + r, y + h - r, w - 2 * r, r, color, alpha) // bottom band

	// Corners outside the clip are skipped whole: a partial frame walks every
	// rounded shape on the screen, and most of them are nowhere near it.
	left := c.clip_touches(x, y, r, h)
	right := c.clip_touches(x + w - r, y, r, h)
	top := c.clip_touches(x, y, w, r)
	bottom := c.clip_touches(x, y + h - r, w, r)
	if !(left || right) || !(top || bottom) {
		return
	}
	rf := f64(r)
	for cy := 0; cy < r; cy++ {
		for cx := 0; cx < r; cx++ {
			coverage := corner_coverage(f64(cx) + 0.5, f64(cy) + 0.5, rf, rf, rf)
			if coverage == 0 {
				continue
			}
			a := if alpha >= 255 { coverage } else { coverage * alpha / 255 }
			if top && left {
				c.blend_pixel(x + cx, y + cy, color, a)
			}
			if top && right {
				c.blend_pixel(x + w - 1 - cx, y + cy, color, a)
			}
			if bottom && left {
				c.blend_pixel(x + cx, y + h - 1 - cy, color, a)
			}
			if bottom && right {
				c.blend_pixel(x + w - 1 - cx, y + h - 1 - cy, color, a)
			}
		}
	}
}

// clip_touches reports whether any of the rectangle can be drawn.
@[inline]
fn (c &Canvas) clip_touches(x int, y int, w int, h int) bool {
	return w > 0 && h > 0 && x < c.clip.x + c.clip.w && x + w > c.clip.x
		&& y < c.clip.y + c.clip.h && y + h > c.clip.y
}

// stroke_round_rect outlines a shape with a one pixel edge, taking the ring
// between two coverages so the corners are antialiased like the fill's.
fn (mut c Canvas) stroke_round_rect(x int, y int, w int, h int, radius int, color u32, alpha u32) {
	if w <= 0 || h <= 0 {
		return
	}
	c.blend_rect(x + radius, y, w - 2 * radius, 1, color, alpha)
	c.blend_rect(x + radius, y + h - 1, w - 2 * radius, 1, color, alpha)
	c.blend_rect(x, y + radius, 1, h - 2 * radius, color, alpha)
	c.blend_rect(x + w - 1, y + radius, 1, h - 2 * radius, color, alpha)

	if radius <= 0 {
		return
	}
	rf := f64(radius)
	for cy := 0; cy < radius; cy++ {
		for cx := 0; cx < radius; cx++ {
			px := f64(cx) + 0.5
			py := f64(cy) + 0.5
			outer := corner_coverage(px, py, rf, rf, rf)
			inner := corner_coverage(px, py, rf, rf, rf - 1.0)
			if outer <= inner {
				continue
			}
			a := (outer - inner) * alpha / 255
			c.blend_pixel(x + cx, y + cy, color, a)
			c.blend_pixel(x + w - 1 - cx, y + cy, color, a)
			c.blend_pixel(x + cx, y + h - 1 - cy, color, a)
			c.blend_pixel(x + w - 1 - cx, y + h - 1 - cy, color, a)
		}
	}
}

// fill_stroke_hidpi_circle draws the small circular controls directly on the
// native pixel grid.  Most chrome is deliberately made from logical pixels so
// its dimensions remain stable at either display scale.  A 12-point traffic
// light is different: expanding its 1x edge into 2x2 blocks makes the curve
// visibly stepped on a HiDPI panel.  Sampling every physical pixel keeps the
// same logical diameter while giving the disc and its ring a proper smooth
// edge.
fn (mut c Canvas) fill_stroke_hidpi_circle(x int, y int, w int, h int, border_width int, fill u32, edge u32) {
	if c.scale <= 1 || w <= 0 || h <= 0 {
		return
	}
	diameter := if w < h { w } else { h }
	physical_diameter := diameter * c.scale
	if physical_diameter <= 0 {
		return
	}
	center_x := x * c.scale + w * c.scale / 2
	center_y := y * c.scale + h * c.scale / 2
	radius := f64(physical_diameter) / 2
	inner_radius := radius - f64(border_width * c.scale)
	left := center_x - physical_diameter / 2
	top := center_y - physical_diameter / 2

	for py := top; py < top + physical_diameter; py++ {
		for px := left; px < left + physical_diameter; px++ {
			outer := corner_coverage(f64(px) + 0.5, f64(py) + 0.5, f64(center_x), f64(center_y), radius)
			if outer == 0 {
				continue
			}
			c.blend_physical_pixel(px, py, fill, outer)
			if inner_radius > 0 {
				inner := corner_coverage(f64(px) + 0.5, f64(py) + 0.5, f64(center_x), f64(center_y), inner_radius)
				if outer > inner {
					c.blend_physical_pixel(px, py, edge, outer - inner)
				}
			}
		}
	}
}

@[inline]
fn distance_to_segment(px f64, py f64, x0 f64, y0 f64, x1 f64, y1 f64) f64 {
	dx := x1 - x0
	dy := y1 - y0
	length_squared := dx * dx + dy * dy
	if length_squared <= 0 {
		return math.sqrt((px - x0) * (px - x0) + (py - y0) * (py - y0))
	}
	mut position := ((px - x0) * dx + (py - y0) * dy) / length_squared
	if position < 0 {
		position = 0
	} else if position > 1 {
		position = 1
	}
	nearest_x := x0 + position * dx
	nearest_y := y0 + position * dy
	return math.sqrt((px - nearest_x) * (px - nearest_x) + (py - nearest_y) * (py - nearest_y))
}

// draw_hidpi_checkmark samples Catalina's compact two-segment tick directly
// on the backing store. Enlarging the 1x DDA version made every diagonal a
// staircase of square 2x2 blocks on Retina/HiDPI displays.
fn (mut c Canvas) draw_hidpi_checkmark(x int, y int, size int, color u32) {
	if c.scale <= 1 || size < 10 {
		return
	}
	scale := f64(c.scale)
	x0 := (f64(x) + 3.25) * scale
	y0 := (f64(y) + f64(size) * 0.52) * scale
	x1 := (f64(x) + 6.0) * scale
	y1 := (f64(y) + f64(size) - 3.75) * scale
	x2 := (f64(x) + f64(size) - 2.75) * scale
	y2 := (f64(y) + 3.25) * scale
	radius := 0.9 * scale
	physical_x := x * c.scale
	physical_y := y * c.scale
	physical_size := size * c.scale
	for py := physical_y; py < physical_y + physical_size; py++ {
		for px := physical_x; px < physical_x + physical_size; px++ {
			center_x := f64(px) + 0.5
			center_y := f64(py) + 0.5
			first := distance_to_segment(center_x, center_y, x0, y0, x1, y1)
			second := distance_to_segment(center_x, center_y, x1, y1, x2, y2)
			distance := if first < second { first } else { second }
			mut coverage := u32(0)
			if distance <= radius - 0.5 {
				coverage = 255
			} else if distance < radius + 0.5 {
				coverage = u32((radius + 0.5 - distance) * 255)
			}
			c.blend_physical_pixel(px, py, color, coverage)
		}
	}
}

// draw_download_icon draws the Downloads mark, an arrow onto a bar inside a
// ring. Like the checkmark it measures each backing pixel's distance to the
// strokes, so the ring and the round ends stay smooth at either scale. The
// proportions are the artwork's, in units of the ring's outer radius.
fn (mut c Canvas) draw_download_icon(x int, y int, w int, h int, color u32) {
	size := if w < h { w } else { h }
	if size <= 0 || c.scale <= 0 {
		return
	}
	scale := f64(c.scale)
	center_x := (f64(x) + f64(w) / 2) * scale
	center_y := (f64(y) + f64(h) / 2) * scale
	outer := f64(size) * 0.47 * scale
	// Thinner than a logical pixel, a stroke fades rather than thins.
	ring := if outer * 0.116 > scale { outer * 0.116 } else { scale }
	arrow := if outer * 0.2 > 1.5 * scale { outer * 0.2 } else { 1.5 * scale }
	bar := if outer * 0.123 > scale { outer * 0.123 } else { scale }
	ring_radius := outer - ring / 2
	tip := outer * 0.3
	arm := outer * 0.32
	bar_y := outer * 0.533
	bar_end := outer * 0.41
	left := int(center_x - outer) - 1
	top := int(center_y - outer) - 1
	right := int(center_x + outer) + 1
	bottom := int(center_y + outer) + 1
	for py := top; py <= bottom; py++ {
		for px := left; px <= right; px++ {
			sx := f64(px) + 0.5 - center_x
			sy := f64(py) + 0.5 - center_y
			// The distance outside the nearest stroke, negative inside it.
			ring_off := math.sqrt(sx * sx + sy * sy) - ring_radius
			mut edge := (if ring_off < 0 { -ring_off } else { ring_off }) - ring / 2
			for part in [
				distance_to_segment(sx, sy, 0, -outer * 0.5, 0, tip) - arrow / 2,
				distance_to_segment(sx, sy, -arm, 0, 0, tip) - arrow / 2,
				distance_to_segment(sx, sy, arm, 0, 0, tip) - arrow / 2,
				distance_to_segment(sx, sy, -bar_end, bar_y, bar_end, bar_y) - bar / 2,
			]! {
				if part < edge {
					edge = part
				}
			}
			if edge < 0.5 {
				coverage := if edge <= -0.5 { u32(255) } else { u32((0.5 - edge) * 255) }
				c.blend_physical_pixel(px, py, color, coverage)
			}
		}
	}
}

// drop_shadow stacks a few translucent rounded rects behind a window.
// Layering cheap shapes reads as a soft edge without the cost of a real blur.
fn (mut c Canvas) drop_shadow(x int, y int, w int, h int, radius int, spread int, alpha u32) {
	for i := spread; i >= 1; i-- {
		layer := alpha * u32(spread - i + 1) / u32(spread * 3)
		c.blend_round_rect(x - i, y - i + 2, w + 2 * i, h + 2 * i, radius + i, 0x000000, layer)
	}
}

// The widest shadow drop_shadow_behind blends in one pass.
const shadow_max_spread = 15

// drop_shadow_behind is drop_shadow for a rounded shape the caller then fills
// opaquely, drawn only where it shows and, along the straight edges, one
// blend per pixel. There a pixel's layers depend only on its distance from
// the shape, so what they stack up to is worked out once per distance. The
// corners, where the layers curve, are drawn layer by layer as before. The
// seven layers blended over the whole window were the most expensive thing in
// a frame.
fn (mut c Canvas) drop_shadow_behind(x int, y int, w int, h int, radius int, spread int, alpha u32) {
	half := if w < h { w / 2 } else { h / 2 }
	r := if radius > half { half } else if radius > 0 { radius } else { 0 }
	if spread < 3 || spread > shadow_max_spread || c.clip.mask_radius != 0 || w - 2 * r <= 0
		|| h + 2 - 2 * r <= 2 {
		c.drop_shadow_banded(x, y, w, h, radius, spread, alpha)
		return
	}
	// Layer i reaches i pixels out from the shape, 2 lower, with a radius of
	// r + i, so a pixel d out along an edge is under layers d..spread.
	mut combined := [shadow_max_spread + 1]u32{}
	mut transmitted := 1.0
	for d := spread; d >= 1; d-- {
		layer := alpha * u32(spread - d + 1) / u32(spread * 3)
		transmitted *= f64(255 - layer) / 255.0
		combined[d] = u32(255.0 - transmitted * 255.0 + 0.5)
	}
	top := y - spread + 2
	bottom := y + h + spread + 2
	// Above and below, between the corners. The two rows straight under the
	// shape are under every layer.
	for py := top; py < y; py++ {
		c.darken_rect(x + r, py, x + w - r, py + 1, combined[y + 2 - py])
	}
	for py := y + h; py < bottom; py++ {
		d := py - y - h - 1
		c.darken_rect(x + r, py, x + w - r, py + 1, combined[if d < 1 { 1 } else { d }])
	}
	// Left and right, between the corners.
	side_top := y + 2 + r
	side_bottom := y + h + 2 - r
	for d := 1; d <= spread; d++ {
		c.darken_rect(x - d, side_top, x - d + 1, side_bottom, combined[d])
		c.darken_rect(x + w + d - 1, side_top, x + w + d, side_bottom, combined[d])
	}
	c.drop_shadow_band(x - spread, top, spread + r, side_top - top, x, y, w, h, radius,
		spread, alpha)
	c.drop_shadow_band(x + w - r, top, spread + r, side_top - top, x, y, w, h, radius,
		spread, alpha)
	c.drop_shadow_band(x - spread, side_bottom, spread + r, bottom - side_bottom, x, y, w,
		h, radius, spread, alpha)
	c.drop_shadow_band(x + w - r, side_bottom, spread + r, bottom - side_bottom, x, y, w,
		h, radius, spread, alpha)
}

// darken_rect blends black at `alpha` over a logical rectangle, within the
// clip.
fn (mut c Canvas) darken_rect(x0 int, y0 int, x1 int, y1 int, alpha u32) {
	left := if x0 > c.clip.x { x0 } else { c.clip.x }
	top := if y0 > c.clip.y { y0 } else { c.clip.y }
	right := if x1 < c.clip.x + c.clip.w { x1 } else { c.clip.x + c.clip.w }
	bottom := if y1 < c.clip.y + c.clip.h { y1 } else { c.clip.y + c.clip.h }
	if right <= left || bottom <= top || alpha == 0 {
		return
	}
	c.fill_area(left, top, right, bottom, 0x000000, alpha)
}

// drop_shadow_banded is drop_shadow_behind for any shape: the layers are
// blended in the bands around the shape's opaque middle, which the caller's
// fill covers.
fn (mut c Canvas) drop_shadow_banded(x int, y int, w int, h int, radius int, spread int, alpha u32) {
	half := if w < h { w / 2 } else { h / 2 }
	r := if radius > half { half } else if radius > 0 { radius } else { 0 }
	top := y + r
	bottom := y + h - r
	if bottom <= top {
		c.drop_shadow(x, y, w, h, radius, spread, alpha)
		return
	}
	outer_x := x - spread
	outer_w := w + 2 * spread
	outer_top := y - spread + 2
	outer_bottom := y + h + spread + 2
	c.drop_shadow_band(outer_x, outer_top, outer_w, top - outer_top, x, y, w, h, radius,
		spread, alpha)
	c.drop_shadow_band(outer_x, bottom, outer_w, outer_bottom - bottom, x, y, w, h, radius,
		spread, alpha)
	c.drop_shadow_band(outer_x, top, spread, bottom - top, x, y, w, h, radius, spread, alpha)
	c.drop_shadow_band(x + w, top, spread, bottom - top, x, y, w, h, radius, spread, alpha)
}

fn (mut c Canvas) drop_shadow_band(band_x int, band_y int, band_w int, band_h int, x int, y int,
	w int, h int, radius int, spread int, alpha u32) {
	if !c.clip_touches(band_x, band_y, band_w, band_h) {
		return
	}
	saved := c.push_clip_rect(band_x, band_y, band_w, band_h)
	c.drop_shadow(x, y, w, h, radius, spread, alpha)
	c.restore_clip(saved)
}

fn (mut c Canvas) fill_circle(cx int, cy int, radius int, color u32) {
	rf := f64(radius)
	for dy := -radius; dy <= radius; dy++ {
		for dx := -radius; dx <= radius; dx++ {
			c.blend_pixel(cx + dx, cy + dy, color, corner_coverage(f64(dx), f64(dy), 0, 0, rf))
		}
	}
}

// draw_line is only ever asked for the short strokes inside a title bar
// glyph, so a plain DDA with a square pen is enough.
fn (mut c Canvas) draw_line(x0 int, y0 int, x1 int, y1 int, color u32, thickness int) {
	dx := x1 - x0
	dy := y1 - y0
	steps := if abs_int(dx) > abs_int(dy) { abs_int(dx) } else { abs_int(dy) }
	if steps == 0 {
		c.fill_rect(x0, y0, thickness, thickness, color)
		return
	}
	for i := 0; i <= steps; i++ {
		c.fill_rect(x0 + dx * i / steps, y0 + dy * i / steps, thickness, thickness, color)
	}
}

@[inline]
fn abs_int(v int) int {
	return if v < 0 { -v } else { v }
}
