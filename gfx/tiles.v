// SPDX-License-Identifier: GPL-2.0-or-later
// Copyright (c) 2026 Alexander Medvednikov

// Turning a batch of commands into what a GPU kernel executes.
//
// The destination is divided into 32x32 tiles. Each tile gets the list of the
// commands that touch it, in the order they were recorded, so the kernel
// applies them to a pixel one after the other and blending comes out the same
// as on the CPU. Commands hidden in a tile by a later opaque one that covers
// all of it are left out of its list.
//
// A program is three arrays of 32-bit words:
//
//	tiles     a header {stride, width, height, 0}, then one entry per touched
//	          tile: {x | y << 16, first list index, list length, flags}
//	list      command indices, tile after tile
//	commands  16 words each, laid out as the gpu_word_ constants say
//
// It is the same for every GPU backend; only the kernel that reads it and the
// meaning of a source address differ.
module gfx

pub const gpu_tile = 32

// What a GPU command does, in its first word's low byte. The kernels test
// these as ranges: below mask, pixels are read at the destination's scale;
// above it, at another.
const gpu_op_solid = 0
const gpu_op_copy = 1
const gpu_op_image = 2
const gpu_op_mask = 3
const gpu_op_nearest = 4
const gpu_op_bilinear = 5

// Set in the first word when red and blue are exchanged on the way.
const gpu_swap = u32(1) << 8

const gpu_command_words = 16
const gpu_tile_words = 4
// In a tile entry: the first command covers the tile, so its pixels need not
// be read.
const gpu_tile_covered = u32(1)

// GpuPlan is one batch bound for a GPU: where its pixels go and how big its
// program is. The scratch arrays are kept from batch to batch.
struct GpuPlan {
mut:
	columns int
	rows    int
	counts  []u32
	covered []u8
	tiles   int
	entries int
}

@[inline]
fn (p &GpuPlan) program_bytes(commands int) int {
	return ((p.tiles + 1) * gpu_tile_words + p.entries + commands * gpu_command_words) * 4
}

// hides reports whether the command leaves nothing of what was under it.
@[inline]
fn (c &Command) hides() bool {
	return match c.op {
		.fill, .copy, .scale { true }
		.blend, .mask, .image { false }
	}
}

// tile_span is the tiles a clip touches: first column, last, first row, last.
@[inline]
fn tile_span(clip Rect) (int, int, int, int) {
	return clip.x / gpu_tile, (clip.x + clip.w - 1) / gpu_tile, clip.y / gpu_tile, (clip.y +
		clip.h - 1) / gpu_tile
}

// covers reports whether the clip includes all of a tile's pixels that are on
// the destination.
@[inline]
fn (p &GpuPlan) covers(clip Rect, column int, row int, width int, height int) bool {
	right := if (column + 1) * gpu_tile < width { (column + 1) * gpu_tile } else { width }
	bottom := if (row + 1) * gpu_tile < height { (row + 1) * gpu_tile } else { height }
	return clip.x <= column * gpu_tile && clip.y <= row * gpu_tile && clip.x + clip.w >= right
		&& clip.y + clip.h >= bottom
}

// plan works out every tile's list length. Commands are taken last first, so
// that what a later one hides is known when an earlier one is reached.
fn (mut p GpuPlan) plan(commands &Command, count int, width int, height int) {
	p.columns = (width + gpu_tile - 1) / gpu_tile
	p.rows = (height + gpu_tile - 1) / gpu_tile
	total := p.columns * p.rows
	if p.counts.len < total {
		unsafe {
			p.counts.free()
			p.covered.free()
		}
		p.counts = []u32{len: total}
		p.covered = []u8{len: total}
	} else {
		unsafe {
			vmemset(p.counts.data, 0, total * 4)
			vmemset(p.covered.data, 0, total)
		}
	}
	counts := unsafe { &u32(p.counts.data) }
	covered := unsafe { &u8(p.covered.data) }
	for k := count - 1; k >= 0; k-- {
		c := unsafe { &commands[k] }
		c0, c1, r0, r1 := tile_span(c.clip)
		hides := c.hides()
		for row := r0; row <= r1; row++ {
			for column := c0; column <= c1; column++ {
				at := row * p.columns + column
				unsafe {
					if covered[at] != 0 {
						continue
					}
					counts[at]++
					if hides && p.covers(c.clip, column, row, width, height) {
						covered[at] = 1
					}
				}
			}
		}
	}
	p.tiles = 0
	p.entries = 0
	for i in 0 .. total {
		if unsafe { counts[i] } != 0 {
			p.tiles++
			p.entries += int(unsafe { counts[i] })
		}
	}
}

// emit writes the planned program to `memory`, which is program_bytes() long:
// the tiles, then the list, then the commands.
fn (mut p GpuPlan) emit(commands &Command, count int, dst Surface, width int, height int, memory voidptr) {
	total := p.columns * p.rows
	counts := unsafe { &u32(p.counts.data) }
	covered := unsafe { &u8(p.covered.data) }
	tiles := unsafe { &u32(memory) }
	list := unsafe { tiles + (p.tiles + 1) * gpu_tile_words }
	words := unsafe { list + p.entries }
	unsafe {
		tiles[0] = u32(dst.stride)
		tiles[1] = u32(width)
		tiles[2] = u32(height)
		tiles[3] = 0
	}
	mut tile := 1
	mut first := u32(0)
	for i in 0 .. total {
		length := unsafe { counts[i] }
		if length == 0 {
			continue
		}
		entry := unsafe { tiles + tile * gpu_tile_words }
		unsafe {
			entry[0] = u32((i % p.columns) * gpu_tile) | u32((i / p.columns) * gpu_tile) << 16
			entry[1] = first
			entry[2] = length
			entry[3] = if covered[i] != 0 { gpu_tile_covered } else { u32(0) }
		}
		first += length
		// From here on, where the tile's next command goes: one past it, as
		// the commands are again taken last first.
		unsafe {
			counts[i] = first
			covered[i] = 0
		}
		tile++
	}
	for k := count - 1; k >= 0; k-- {
		c := unsafe { &commands[k] }
		c0, c1, r0, r1 := tile_span(c.clip)
		hides := c.hides()
		for row := r0; row <= r1; row++ {
			for column := c0; column <= c1; column++ {
				at := row * p.columns + column
				unsafe {
					if covered[at] != 0 {
						continue
					}
					counts[at]--
					list[counts[at]] = u32(k)
					if hides && p.covers(c.clip, column, row, width, height) {
						covered[at] = 1
					}
				}
			}
		}
	}
	for k in 0 .. count {
		encode_gpu_command(unsafe { &commands[k] }, unsafe { words + k * gpu_command_words })
	}
}

// scale_parts splits n * source / target into whole pixels per step and a
// 32-bit fraction, rounded up: n * quotient + (n * fraction >> 32) is exact
// for every n and target up to max_texture_side.
@[inline]
fn scale_parts(source int, target int) (u32, u32) {
	remainder := u64(source % target)
	return u32(source / target), u32((remainder << 32 + u64(target) - 1) / u64(target))
}

fn encode_gpu_command(c &Command, words &u32) {
	swap := c.op != .fill && c.op != .blend && c.op != .mask && c.src.format != c.dst.format
	mut op := u32(0)
	mut color := u32(0)
	mut alpha := u32(255)
	mut pixel_mask := u32(0xffffffff)
	mut address := u64(0)
	mut stride := u32(0)
	mut w := [5]u32{}
	match c.op {
		.fill {
			op = gpu_op_solid
			color = color_for(c.dst.format, c.color)
		}
		.blend {
			op = gpu_op_solid
			color = color_for(c.dst.format, c.color)
			alpha = u32(c.alpha)
		}
		.copy, .image {
			op = if c.op == .copy { u32(gpu_op_copy) } else { u32(gpu_op_image) }
			if c.op == .image || c.flags & flag_opaque != 0 {
				pixel_mask = 0x00ffffff
			}
			stride = u32(c.src.stride)
			address = c.src.gpu_address + u64(i64(c.source.y) * i64(c.src.stride) + i64(c.source.x)) * 4
		}
		.mask {
			op = gpu_op_mask
			color = color_for(c.dst.format, c.color)
			alpha = u32(c.alpha)
			stride = u32(c.src.stride)
			address = c.src.gpu_address + u64(i64(c.source.y) * i64(c.src.stride) + i64(c.source.x))
		}
		.scale {
			stride = u32(c.src.stride)
			address = c.src.gpu_address + u64(i64(c.source.y) * i64(c.src.stride) + i64(c.source.x)) * 4
			w[0] = u32(c.clip.x - c.target.x) | u32(c.clip.y - c.target.y) << 16
			if c.filter == .nearest {
				op = gpu_op_nearest
				if c.flags & flag_opaque != 0 {
					pixel_mask = 0x00ffffff
				}
				w[1], w[2] = scale_parts(c.source.w, c.target.w)
				w[3], w[4] = scale_parts(c.source.h, c.target.h)
			} else {
				op = gpu_op_bilinear
				w[1] = if c.target.w > 1 { u32(i64(c.source.w - 1) * 65536 / (c.target.w - 1)) } else { u32(0) }
				w[2] = u32(c.source.w - 1) | u32(c.source.h - 1) << 16
				w[3] = if c.target.h > 1 { u32(i64(c.source.h - 1) * 65536 / (c.target.h - 1)) } else { u32(0) }
				w[4] = u32(c.target.w - 1) | u32(c.target.h - 1) << 16
			}
		}
	}
	if swap {
		op |= gpu_swap
	}
	unsafe {
		words[0] = op
		words[1] = color
		words[2] = alpha
		words[3] = pixel_mask
		words[4] = u32(c.clip.x) | u32(c.clip.y) << 16
		words[5] = u32(c.clip.w) | u32(c.clip.h) << 16
		words[6] = u32(address)
		words[7] = u32(address >> 32)
		words[8] = stride
		words[9] = w[0]
		words[10] = w[1]
		words[11] = w[2]
		words[12] = w[3]
		words[13] = w[4]
		words[14] = 0
		words[15] = 0
	}
}

// A scaled command's clip may start negative targets away: the offsets are 16
// bits, which holds every target the recorder accepts for a GPU.
fn gpu_can_scale(target Rect, clip Rect) bool {
	return clip.x - target.x <= 0xffff && clip.y - target.y <= 0xffff && target.w <= max_texture_side
		&& target.h <= max_texture_side
}
