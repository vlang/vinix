// SPDX-License-Identifier: GPL-2.0-only OR MIT
module main

import gpu.dcp.scanout

struct Property {
mut:
	bytes []u8
}

fn (mut p Property) word(word u32) {
	for i in 0 .. 4 { p.bytes << u8(word >> (i * 8)) }
}

fn (mut p Property) tag(kind u32, count int) {
	for p.bytes.len % 4 != 0 { p.bytes << u8(0) }
	p.word((kind << 24) | u32(count))
}

fn (mut p Property) key(key string) {
	p.tag(9, key.len)
	p.bytes << key.bytes()
}

fn (mut p Property) number(key string, value u32) {
	p.integer(key, i64(value))
}

fn (mut p Property) integer(key string, value i64) {
	p.key(key)
	p.tag(4, 64)
	p.word(u32(value))
	p.word(u32(u64(value) >> 32))
}

fn (mut p Property) boolean(key string, value bool) {
	p.key(key)
	p.tag(11, int(value))
}

fn (mut p Property) axis(key string, active u32, total u32, rate u32) {
	p.key(key)
	p.tag(1, 5)
	p.number('Active', active)
	p.number('Total', total)
	p.number('FrontPorch', 8)
	p.number('SyncWidth', 8)
	p.number('PreciseSyncRate', rate)
}

fn (mut p Property) color(id u32, score i64, eotf u32) {
	p.tag(1, 8)
	p.number('ID', id)
	p.integer('Score', score)
	p.number('Colorimetry', 10)
	p.number('Depth', 8)
	p.number('DynamicRange', 0)
	p.number('PixelEncoding', 0)
	p.number('EOTF', eotf)
	p.boolean('IsVirtual', false)
}

fn (mut p Property) mode(id u32, virtual bool) {
	p.tag(1, 6)
	p.number('ID', id)
	p.number('Score', 3)
	p.axis('HorizontalAttributes', 2560, 2720, 0)
	p.axis('VerticalAttributes', 1600, 1640, 60 << 16)
	p.boolean('IsVirtual', virtual)
	p.key('ColorModes')
	p.tag(2, 4)
	p.color(4, 10, 0)
	p.color(9, 90, 2) // HDR even though the score is higher
	p.color(8, -1, 0)
	p.color(7, 0x1_0000_0000, 0)
}

fn test_firmware_timing_catalog_and_mode_id_request() {
	mut property := Property{}
	property.word(0xd3)
	property.tag(2, 2)
	property.mode(0x1204, false)
	property.mode(0x1222, true)
	decoded := scanout.parse_catalog(property.bytes.data, property.bytes.len)?
	assert decoded.count == 1
	entry := decoded.modes[0]
	assert entry.timing == 0x1204 && entry.color == 7
	assert entry.width == 2560 && entry.height == 1600 && entry.rate_fp == 60 << 16
	assert scanout.mode_request(entry) == [u8(7), 0, 0, 0, 0x04, 0x12, 0, 0]!
	for length in 0 .. property.bytes.len {
		assert scanout.parse_catalog(property.bytes.data, length) == none
	}
	mut duplicate := Property{}
	duplicate.word(0xd3)
	duplicate.tag(2, 2)
	duplicate.mode(0x1204, false)
	duplicate.mode(0x1204, false)
	assert scanout.parse_catalog(duplicate.bytes.data, duplicate.bytes.len) == none
}

fn le32(data []u8, start int) u32 {
	return unsafe { scanout.get32(&data[start]) }
}

fn test_firmware_rgb_masks() {
	assert scanout.framebuffer_format(8, 8, 8, 16, 8, 0)? == scanout.format_bgra
	assert scanout.framebuffer_format(8, 8, 8, 0, 8, 16)? == scanout.format_rgba
	assert scanout.framebuffer_format(10, 10, 10, 20, 10, 0)? == scanout.format_w30r
	assert scanout.framebuffer_format(10, 10, 10, 16, 8, 0) == none
}

fn test_surface_swap_layout_and_buffer_bounds() {
	surface := scanout.Surface{
		iova:   0x1_0020_0000
		width:  2560
		height: 1600
		stride: 10240
		format: scanout.format_bgra
	}
	mode := scanout.DisplayMode{ width: 1920, height: 1200, rate_fp: 60 << 16 }
	for version in [scanout.Layout.v12_3, .v13_3] {
		response, size, surface_offset, iova_offset, null_offset := if version == .v12_3 {
			8, 0xb64, 0x320, 0xb30, 0xb5e
		} else {
			12, 0x1884, 0x468, 0xd18, 0x1877
		}
		mut data := []u8{len: size + 1, init: 0x5a}
		assert scanout.encode_swap(mut data, version, surface, mode)
		assert scanout.swap_layout(version).response_size == response
		assert data[size] == 0x5a
		assert le32(data, 0x6c) == 2560 && le32(data, 0x70) == 1600
		assert le32(data, 0xcc) == 1920 && le32(data, 0xd0) == 1200
		assert le32(data, 0x104) == le32(data, 0x108)
		assert data[surface_offset + 2] == 1
		assert data[surface_offset + 11..surface_offset + 15].bytestr() == 'ARGB'
		assert le32(data, surface_offset + 21) == 10240
		assert le32(data, surface_offset + 109) == 10240 * 1600
		assert le32(data, iova_offset) == 0x0020_0000 && le32(data, iova_offset + 4) == 1
		assert data[null_offset..null_offset + 4] == [u8(0), 1, 1, 1]
		ten_bit := scanout.Surface{ ...surface, format: scanout.format_w30r }
		assert scanout.encode_swap(mut data, version, ten_bit, mode)
		assert data[surface_offset + 2] == 0
		assert le32(data, surface_offset + 11) == 0x7733_3072
		mut short := []u8{len: size - 1, init: 0x5a}
		assert !scanout.encode_swap(mut short, version, surface, mode)
		assert short[0] == 0x5a
		assert !scanout.encode_swap(mut data, version, surface, scanout.DisplayMode{ width: 1024, height: 768 })
	}
}
