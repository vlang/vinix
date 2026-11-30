// SPDX-License-Identifier: GPL-2.0-or-later
// Copyright (c) 2026 Alexander Medvednikov

// The CPU executor, which is also the definition of every operation: any
// other backend must produce these exact bits. The loops are written so the C
// compiler vectorises them: rows are reached through local pointers and the
// per-pixel work has no calls.
module gfx

// blend mixes src over dst at coverage a (0..255). The doubled shift is the
// usual divide by 255, exact at both ends: 255 gives src untouched (its
// unused byte included), 0 gives dst. Partial coverage writes opaque pixels.
@[inline]
pub fn blend(dst u32, src u32, a u32) u32 {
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

// bilinear weighs four neighbours by 8-bit fractions (0..255 of the way to
// the right and down). The result is opaque.
@[inline]
pub fn bilinear(top_left u32, top_right u32, bottom_left u32, bottom_right u32, fraction_x u32,
	fraction_y u32) u32 {
	inverse_x := 256 - fraction_x
	inverse_y := 256 - fraction_y
	tl := inverse_x * inverse_y
	tr := fraction_x * inverse_y
	bl := inverse_x * fraction_y
	br := fraction_x * fraction_y
	red := (((top_left >> 16) & 0xff) * tl + ((top_right >> 16) & 0xff) * tr +
		((bottom_left >> 16) & 0xff) * bl + ((bottom_right >> 16) & 0xff) * br + 32768) >> 16
	green := (((top_left >> 8) & 0xff) * tl + ((top_right >> 8) & 0xff) * tr +
		((bottom_left >> 8) & 0xff) * bl + ((bottom_right >> 8) & 0xff) * br + 32768) >> 16
	blue := ((top_left & 0xff) * tl + (top_right & 0xff) * tr + (bottom_left & 0xff) * bl +
		(bottom_right & 0xff) * br + 32768) >> 16
	return red << 16 | green << 8 | blue
}

// swap_red_blue converts between xrgb8888 and xbgr8888 and clears the
// unused byte.
@[inline]
fn swap_red_blue(pixel u32) u32 {
	return (pixel & 0xff) << 16 | (pixel & 0xff00) | (pixel >> 16) & 0xff
}

// color_for is an 0xRRGGBB color as the destination stores it.
@[inline]
fn color_for(format Format, color u32) u32 {
	return if format == .xbgr8888 { swap_red_blue(color) | (color & 0xff000000) } else { color }
}

@[inline]
fn row32(s Surface, x int, y int) &u32 {
	return unsafe { &u32(s.data) + i64(y) * i64(s.stride) + x }
}

@[inline]
fn row8(s Surface, x int, y int) &u8 {
	return unsafe { &u8(s.data) + i64(y) * i64(s.stride) + x }
}

fn execute(c &Command) {
	match c.op {
		.fill { execute_fill(c) }
		.blend { execute_blend(c) }
		.copy { execute_copy(c) }
		.scale { execute_scale(c) }
		.mask { execute_mask(c) }
		.image { execute_image(c) }
	}
}

fn execute_fill(c &Command) {
	w := c.clip.w
	if c.dst.format == .a8 {
		for y in c.clip.y .. c.clip.y + c.clip.h {
			unsafe { vmemset(row8(c.dst, c.clip.x, y), int(c.color & 0xff), w) }
		}
		return
	}
	color := color_for(c.dst.format, c.color)
	for y in c.clip.y .. c.clip.y + c.clip.h {
		row := row32(c.dst, c.clip.x, y)
		for i := 0; i < w; i++ {
			unsafe {
				row[i] = color
			}
		}
	}
}

fn execute_blend(c &Command) {
	a := u32(c.alpha)
	inv := 255 - a
	color := color_for(c.dst.format, c.color)
	// The source's share of each pixel is the same everywhere.
	src_rb := (color & 0xff00ff) * a + 0x800080
	src_g := (color & 0x00ff00) * a + 0x008000
	w := c.clip.w
	for y in c.clip.y .. c.clip.y + c.clip.h {
		row := row32(c.dst, c.clip.x, y)
		for i := 0; i < w; i++ {
			unsafe {
				d := row[i]
				rb := src_rb + (d & 0xff00ff) * inv
				g := src_g + (d & 0x00ff00) * inv
				row[i] = ((rb + ((rb >> 8) & 0xff00ff)) >> 8) & 0xff00ff | ((g + ((g >> 8) & 0x00ff00)) >> 8) & 0x00ff00
			}
		}
	}
}

fn execute_copy(c &Command) {
	w := c.clip.w
	h := c.clip.h
	element := c.dst.format.bytes_per_element()
	plain := c.src.format == c.dst.format && c.flags & flag_opaque == 0
	// Within one texture a copy downwards must take the rows bottom first.
	same := c.src.data == c.dst.data
	upward := !same || c.clip.y <= c.source.y
	for i in 0 .. h {
		row := if upward { i } else { h - 1 - i }
		if plain {
			unsafe {
				to := if element == 1 {
					voidptr(row8(c.dst, c.clip.x, c.clip.y + row))
				} else {
					voidptr(row32(c.dst, c.clip.x, c.clip.y + row))
				}
				from := if element == 1 {
					voidptr(row8(c.src, c.source.x, c.source.y + row))
				} else {
					voidptr(row32(c.src, c.source.x, c.source.y + row))
				}
				if same {
					vmemmove(to, from, w * element)
				} else {
					vmemcpy(to, from, w * element)
				}
			}
			continue
		}
		to := row32(c.dst, c.clip.x, c.clip.y + row)
		from := row32(c.src, c.source.x, c.source.y + row)
		if same && c.clip.y == c.source.y && c.clip.x > c.source.x {
			// Rightwards within one row: take the pixels last first.
			if c.src.format == c.dst.format {
				for x := w - 1; x >= 0; x-- {
					unsafe {
						to[x] = from[x] & 0x00ffffff
					}
				}
			} else {
				for x := w - 1; x >= 0; x-- {
					unsafe {
						to[x] = swap_red_blue(from[x])
					}
				}
			}
			continue
		}
		if c.src.format == c.dst.format {
			for x := 0; x < w; x++ {
				unsafe {
					to[x] = from[x] & 0x00ffffff
				}
			}
		} else {
			for x := 0; x < w; x++ {
				unsafe {
					to[x] = swap_red_blue(from[x])
				}
			}
		}
	}
}

// Columns of a bilinear scale are worked out once per chunk of this many,
// on the stack, and reused for every row.
const scale_chunk = 256

// Red and blue of a pixel in two 32-bit lanes, far enough apart that four
// 16-bit-weighted sums cannot carry from one into the other.
@[inline]
fn spread_red_blue(p u32) u64 {
	return u64(p & 0xff) | u64(p & 0xff0000) << 16
}

// bilinear_lanes is bilinear() with red and blue multiplied together; the
// bits are the same.
@[inline]
fn bilinear_lanes(tl u32, tr u32, bl u32, br u32, fx u32, fy u32) u32 {
	ix := 256 - fx
	iy := 256 - fy
	w0 := ix * iy
	w1 := fx * iy
	w2 := ix * fy
	w3 := fx * fy
	rb := spread_red_blue(tl) * w0 + spread_red_blue(tr) * w1 + spread_red_blue(bl) * w2 +
		spread_red_blue(br) * w3 + (u64(32768) << 32 | 32768)
	g := ((tl >> 8) & 0xff) * w0 + ((tr >> 8) & 0xff) * w1 + ((bl >> 8) & 0xff) * w2 +
		((br >> 8) & 0xff) * w3 + 32768
	return u32((rb >> 48) & 0xff) << 16 | (g >> 16) << 8 | u32((rb >> 16) & 0xff)
}

fn execute_scale(c &Command) {
	if c.filter == .nearest {
		execute_scale_nearest(c)
	} else {
		execute_scale_bilinear(c)
	}
}

fn execute_scale_nearest(c &Command) {
	convert := c.src.format != c.dst.format
	opaque := c.flags & flag_opaque != 0
	sw := c.source.w
	sh := c.source.h
	tw := c.target.w
	th := c.target.h
	// Each step right moves q source columns and r/tw of another, so the
	// source column is tracked exactly without a division per pixel.
	q := sw / tw
	r := sw % tw
	start := i64(c.clip.x - c.target.x) * sw
	first_sx := int(start / tw)
	first_rem := int(start % tw)
	w := c.clip.w
	mut previous_sy := -1
	for y in c.clip.y .. c.clip.y + c.clip.h {
		sy := c.source.y + int(i64(y - c.target.y) * sh / th)
		to := row32(c.dst, c.clip.x, y)
		// A row that maps to the same source row as the one above is a copy
		// of it; a 2x HiDPI expansion writes half its rows this way.
		if sy == previous_sy {
			unsafe { vmemcpy(to, row32(c.dst, c.clip.x, y - 1), w * 4) }
			continue
		}
		previous_sy = sy
		from := row32(c.src, c.source.x, sy)
		if tw == 2 * sw && !convert {
			// The HiDPI case: every source pixel twice.
			mask := if opaque { u32(0x00ffffff) } else { ~u32(0) }
			mut i := 0
			mut sx := first_sx
			if first_rem != 0 {
				unsafe {
					to[0] = from[sx] & mask
				}
				sx++
				i = 1
			}
			for ; i + 1 < w; i += 2 {
				unsafe {
					value := from[sx] & mask
					to[i] = value
					to[i + 1] = value
				}
				sx++
			}
			if i < w {
				unsafe {
					to[i] = from[sx] & mask
				}
			}
			continue
		}
		mut sx := first_sx
		mut rem := first_rem
		for i := 0; i < w; i++ {
			mut value := unsafe { from[sx] }
			if convert {
				value = swap_red_blue(value)
			} else if opaque {
				value &= 0x00ffffff
			}
			unsafe {
				to[i] = value
			}
			sx += q
			rem += r
			if rem >= tw {
				rem -= tw
				sx++
			}
		}
	}
}

// Bilinear, in 16.16 fixed point. The last row and column are pinned to the
// source's last so the edges never blend in a pixel from outside.
fn execute_scale_bilinear(c &Command) {
	convert := c.src.format != c.dst.format
	sw := c.source.w
	sh := c.source.h
	tw := c.target.w
	th := c.target.h
	step_x := if tw > 1 { i64(sw - 1) * 65536 / (tw - 1) } else { i64(0) }
	step_y := if th > 1 { i64(sh - 1) * 65536 / (th - 1) } else { i64(0) }
	mut column_table := [scale_chunk]int{}
	mut next_table := [scale_chunk]int{}
	mut fraction_table := [scale_chunk]u32{}
	// Through pointers, so the inner loop carries no bounds checks.
	columns := unsafe { &column_table[0] }
	nexts := unsafe { &next_table[0] }
	fractions := unsafe { &fraction_table[0] }
	for chunk_x := c.clip.x; chunk_x < c.clip.x + c.clip.w; chunk_x += scale_chunk {
		n := if c.clip.x + c.clip.w - chunk_x < scale_chunk {
			c.clip.x + c.clip.w - chunk_x
		} else {
			scale_chunk
		}
		for k in 0 .. n {
			i := chunk_x + k - c.target.x
			fixed_x := if i + 1 == tw { i64(sw - 1) * 65536 } else { i64(i) * step_x }
			sx := int(fixed_x >> 16)
			unsafe {
				columns[k] = sx
				nexts[k] = if sx + 1 < sw { sx + 1 } else { sx }
				fractions[k] = u32(fixed_x & 0xffff) >> 8
			}
		}
		for y in c.clip.y .. c.clip.y + c.clip.h {
			j := y - c.target.y
			fixed_y := if j + 1 == th { i64(sh - 1) * 65536 } else { i64(j) * step_y }
			sy := int(fixed_y >> 16)
			ny := if sy + 1 < sh { sy + 1 } else { sy }
			fy := u32(fixed_y & 0xffff) >> 8
			to := row32(c.dst, chunk_x, y)
			top := row32(c.src, c.source.x, c.source.y + sy)
			bottom := row32(c.src, c.source.x, c.source.y + ny)
			for k := 0; k < n; k++ {
				sx := unsafe { columns[k] }
				nx := unsafe { nexts[k] }
				mut tl := unsafe { top[sx] }
				mut tr := unsafe { top[nx] }
				mut bl := unsafe { bottom[sx] }
				mut br := unsafe { bottom[nx] }
				if convert {
					tl = swap_red_blue(tl)
					tr = swap_red_blue(tr)
					bl = swap_red_blue(bl)
					br = swap_red_blue(br)
				}
				unsafe {
					to[k] = bilinear_lanes(tl, tr, bl, br, fractions[k], fy)
				}
			}
		}
	}
}

fn execute_mask(c &Command) {
	color := color_for(c.dst.format, c.color)
	alpha := u32(c.alpha)
	w := c.clip.w
	for row in 0 .. c.clip.h {
		to := row32(c.dst, c.clip.x, c.clip.y + row)
		from := row8(c.src, c.source.x, c.source.y + row)
		for x := 0; x < w; x++ {
			mut a := u32(unsafe { from[x] })
			if a == 0 {
				continue
			}
			if alpha < 255 {
				a = a * alpha / 255
				if a == 0 {
					continue
				}
			}
			unsafe {
				to[x] = blend(to[x], color, a)
			}
		}
	}
}

// An image's pixels carry their own coverage. Red and blue are exchanged with
// the coverage left in place.
fn execute_image(c &Command) {
	swap := c.src.format != c.dst.format
	w := c.clip.w
	for row in 0 .. c.clip.h {
		to := row32(c.dst, c.clip.x, c.clip.y + row)
		from := row32(c.src, c.source.x, c.source.y + row)
		for x := 0; x < w; x++ {
			pixel := unsafe { from[x] }
			a := pixel >> 24
			if a == 0 {
				continue
			}
			color := if swap { swap_red_blue(pixel) } else { pixel & 0x00ffffff }
			unsafe {
				to[x] = blend(to[x], color, a)
			}
		}
	}
}
