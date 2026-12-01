// SPDX-License-Identifier: GPL-2.0-only OR MIT
// Copyright The Asahi Linux Contributors
module scanout

// Packed records from iomfb_template.h and iomfb_plane.h. Offsets are
// byte offsets because IOSurface packs several integers without alignment.
pub const max_swap = 0x1884

pub enum Layout {
	v12_3
	v13_3
}

pub struct SwapLayout {
pub:
	request_size  int
	response_size u32
	status_offset u64
	surface       int
	address       int
	null_surface  int
}

pub fn swap_layout(version Layout) SwapLayout {
	return if version == .v12_3 {
		SwapLayout{0xb64, 8, 1, 0x320, 0xb30, 0xb5e}
	} else {
		SwapLayout{0x1884, 12, 5, 0x468, 0xd18, 0x1877}
	}
}

pub struct Surface {
pub:
	iova   u64
	width  u32
	height u32
	stride u32
	format u32
}

pub const format_bgra = u32(0x4247_5241)
pub const format_rgba = u32(0x5247_4241)
pub const format_w30r = u32(0x7733_3072)

// m1n1 can pass x2r10g10b10 VRAM, which it scans out as w30r.
pub fn framebuffer_format(red_size u32, green_size u32, blue_size u32, red_shift u32,
	green_shift u32, blue_shift u32) ?u32 {
	if red_size == 10 && green_size == 10 && blue_size == 10
		&& red_shift == 20 && green_shift == 10 && blue_shift == 0 {
		return format_w30r
	}
	if red_size != 8 || green_size != 8 || blue_size != 8 || green_shift != 8 { return none }
	if red_shift == 16 && blue_shift == 0 { return format_bgra }
	if red_shift == 0 && blue_shift == 16 { return format_rgba }
	return none
}

pub fn (s Surface) supports(mode DisplayMode) bool {
	return mode.width >= 320 && mode.height >= 200
		&& u64(mode.width) * 2 >= s.width && mode.width <= u64(s.width) * 2
		&& u64(mode.height) * 2 >= s.height && mode.height <= u64(s.height) * 2
		&& mode.rate_fp >= 24 << 16 && mode.rate_fp <= 120 << 16
}

pub fn put32(mut data []u8, offset int, value u32) {
	for i in 0 .. 4 { data[offset + i] = u8(value >> (8 * i)) }
}

fn put64(mut data []u8, offset int, value u64) {
	put32(mut data, offset, u32(value))
	put32(mut data, offset + 4, u32(value >> 32))
}

pub fn mode_request(mode DisplayMode) [8]u8 {
	mut data := [8]u8{}
	for i in 0 .. 4 {
		data[i] = u8(mode.color >> (8 * i))
		data[4 + i] = u8(mode.timing >> (8 * i))
	}
	return data
}

// Fill an A408 request with a single linear surface. Asahi marks XRGB/XBGR
// surfaces premultiplied. The framebuffer keeps its own geometry. The
// destination is the timing selected by A412, so the desktop need not remap.
pub fn encode_swap(mut data []u8, version Layout, surface Surface, mode DisplayMode) bool {
	wire := swap_layout(version)
	if data.len < wire.request_size || !surface.supports(mode) || surface.iova == 0
		|| surface.iova % 0x4000 != 0 || surface.stride % 64 != 0
		|| surface.stride < u64(surface.width) * 4
		|| u64(surface.stride) * surface.height > 0xffff_ffff
		|| surface.format !in [format_bgra, format_rgba, format_w30r] || surface.width == 0
		|| surface.height == 0 {
		return false
	}
	for i in 0 .. wire.request_size { data[i] = 0 }
	for i in 1 .. 4 { data[wire.null_surface + i] = 1 }
	if version == .v13_3 {
		for i in 0x187b .. 0x1880 { data[i] = 1 }
		data[0x1881] = 1
		data[0x1882] = 1
	}
	surface_id := u32(1)
	put32(mut data, 0x54, surface_id)
	put32(mut data, 0x6c, surface.width)
	put32(mut data, 0x70, surface.height)
	put32(mut data, 0xcc, mode.width)
	put32(mut data, 0xd0, mode.height)
	// Surface zero and an opaque black background. Other planes can be
	// cleared even when the firmware advertises only the first two slots.
	put32(mut data, 0x104, 0x8000_0007)
	put32(mut data, 0x108, 0x8000_0007)
	put32(mut data, 0x10c, 0xff00_0000)
	size := surface.stride * surface.height
	off := wire.surface
	data[off + 2] = u8(surface.format != format_w30r)
	put32(mut data, off + 3, 1)
	put32(mut data, off + 7, 1)
	put32(mut data, off + 11, surface.format)
	data[off + 19] = 13 // DCP_XFER_FUNC_SDR
	data[off + 20] = 12 // DCP_COLORSPACE_NATIVE, for the built-in panel
	put32(mut data, off + 21, surface.stride)
	data[off + 25] = 1
	data[off + 27] = 1
	data[off + 28] = 1
	put32(mut data, off + 33, surface.width)
	put32(mut data, off + 37, surface.height)
	put32(mut data, off + 41, size)
	put32(mut data, off + 53, surface_id)
	put64(mut data, off + 81, 1) // has_comp
	put32(mut data, off + 89, surface.width)
	put32(mut data, off + 93, surface.height)
	put32(mut data, off + 105, surface.stride)
	put32(mut data, off + 109, size)
	put64(mut data, off + 329, 1) // has_planes
	put64(mut data, off + 493, 1) // has_compr_info, linear and uncompressed
	put64(mut data, wire.address, surface.iova)
	return true
}
