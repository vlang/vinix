// SPDX-License-Identifier: GPL-2.0-or-later
module remoteshare

import math { max, min }

const version = 'RFB 003.008\n'
const desktop_name = 'Vinix Screen Sharing'
const max_width = 640
const max_height = 480
const max_encodings = 256
const max_clipboard = 4096
const frame_interval = 200

struct PixelFormat {
	bytes   int
	reverse bool
mut:
	maxima [3]u16
	shifts [3]u8
}

fn default_format() PixelFormat {
	mut format := PixelFormat{ bytes: 4 }
	for channel in 0 .. 3 {
		format.maxima[channel] = 255
		format.shifts[channel] = u8(16 - channel * 8)
	}
	return format
}

struct Rect {
	x int
	y int
	w int
	h int
}

pub struct Frame {
pub:
	pixels &u32 = unsafe { nil }
	width  int
	height int
	stride int
}

fn (frame Frame) valid() bool {
	return frame.pixels != unsafe { nil } && frame.width > 0 && frame.height > 0
		&& frame.width <= 16384 && frame.height <= 16384 && frame.stride >= frame.width
}

fn output_size(frame Frame) (int, int) {
	width := min(frame.width, max_width)
	height := min(frame.height, max_height)
	if width * frame.height <= height * frame.width {
		return width, max(1, width * frame.height / frame.width)
	}
	return max(1, height * frame.width / frame.height), height
}

fn get_u16(data &u8, offset int) int {
	return unsafe { int(data[offset]) << 8 | int(data[offset + 1]) }
}

fn get_u32(data &u8, offset int) u32 {
	return unsafe {
		u32(data[offset]) << 24 | u32(data[offset + 1]) << 16 | u32(data[offset + 2]) << 8 |
			u32(data[offset + 3])
	}
}

fn put_u16(mut data []u8, offset int, value int) {
	data[offset] = u8(value >> 8)
	data[offset + 1] = u8(value)
}

fn put_u32(data &u8, offset int, value u32) {
	unsafe {
		data[offset] = u8(value >> 24)
		data[offset + 1] = u8(value >> 16)
		data[offset + 2] = u8(value >> 8)
		data[offset + 3] = u8(value)
	}
}

fn choose_format(data &u8) ?PixelFormat {
	bits := unsafe { int(data[4]) }
	depth := unsafe { int(data[5]) }
	reverse := unsafe { data[6] }
	true_color := unsafe { data[7] }
	if bits !in [8, 16, 32]! || depth < 1 || depth > bits || reverse > 1 || true_color != 1 {
		return none
	}
	mut maxima := [3]u16{}
	mut shifts := [3]u8{}
	mut used := u64(0)
	mut precision := 0
	for i in 0 .. 3 {
		maximum := get_u16(data, 8 + i * 2)
		shift := unsafe { data[14 + i] }
		if maximum == 0 || maximum & (maximum + 1) != 0 || shift >= bits {
			return none
		}
		mask := u64(maximum) << shift
		if mask >= u64(1) << bits || used & mask != 0 {
			return none
		}
		for value := maximum; value > 0; value >>= 1 {
			precision++
		}
		used |= mask
		maxima[i] = u16(maximum)
		shifts[i] = shift
	}
	if precision > depth { return none }
	return PixelFormat{ bytes: bits / 8, reverse: reverse == 1, maxima: maxima, shifts: shifts }
}

fn requested_rect(data &u8, width int, height int) Rect {
	x := min(get_u16(data, 2), width)
	y := min(get_u16(data, 4), height)
	return Rect{ x: x, y: y, w: min(get_u16(data, 6), width - x), h: min(get_u16(data, 8), height - y) }
}

fn combine_rects(a Rect, b Rect) Rect {
	if a.w == 0 || a.h == 0 { return b }
	if b.w == 0 || b.h == 0 { return a }
	x := min(a.x, b.x)
	y := min(a.y, b.y)
	return Rect{ x: x, y: y, w: max(a.x + a.w, b.x + b.w) - x, h: max(a.y + a.h, b.y + b.h) - y }
}

fn encode_frame(mut out []u8, frame Frame, width int, height int, rect Rect, format PixelFormat) int {
	out[0] = 0
	out[1] = 0
	out[2] = 0
	out[3] = 0
	if rect.w == 0 || rect.h == 0 { return 4 }
	out[3] = 1
	put_u16(mut out, 4, rect.x)
	put_u16(mut out, 6, rect.y)
	put_u16(mut out, 8, rect.w)
	put_u16(mut out, 10, rect.h)
	// One rectangle using the baseline raw encoding.
	for offset in 12 .. 16 { out[offset] = 0 }
	mut offset := 16
	for y in rect.y .. rect.y + rect.h {
		row := (y * frame.height / height) * frame.stride
		for x in rect.x .. rect.x + rect.w {
			pixel := unsafe { frame.pixels[row + x * frame.width / width] }
			mut color := u32(0)
			for channel in 0 .. 3 {
				value := (pixel >> (16 - 8 * channel)) & 255
				color |= ((value * format.maxima[channel] + 127) / 255) << format.shifts[channel]
			}
			for i in 0 .. format.bytes {
				byte := if format.reverse { format.bytes - i - 1 } else { i }
				out[offset + i] = u8(color >> (byte * 8))
			}
			offset += format.bytes
		}
	}
	return offset
}
