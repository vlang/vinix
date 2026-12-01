// SPDX-License-Identifier: GPL-2.0-only OR MIT
// Copyright The Asahi Linux Contributors
module scanout

// TimingElements and A412, ported from Asahi's parser.c and iomfb.h.
pub const max_modes = 64
pub const max_property = 1024 * 1024

fn C.__builtin_alloca(uint) voidptr

pub struct DisplayMode {
pub:
	timing  u32
	color   u32
	width   u32
	height  u32
	rate_fp u32
}

pub struct Catalog {
pub mut:
	count int
	modes [max_modes]DisplayMode
}

struct Reader {
	bytes  &u8
	length int
mut:
	pos int
}

fn (mut r Reader) take(count int) ?&u8 {
	if count > r.length - r.pos { return none }
	start := unsafe { r.bytes + r.pos }
	r.pos += count
	return start
}

pub fn get32(p &u8) u32 {
	return unsafe { u32(p[0]) | u32(p[1]) << 8 | u32(p[2]) << 16 | u32(p[3]) << 24 }
}

fn (mut r Reader) tag() ?(u32, int) {
	r.pos = (r.pos + 3) & ~3
	bytes := r.take(4)?
	word := get32(bytes)
	if word & 0x6000_0000 != 0 { return none }
	return (word >> 24) & 31, int(word & 0xff_ffff)
}

fn (mut r Reader) collection(kind u32) ?int {
	type_, count := r.tag()?
	entries := if kind == 1 { count * 2 } else { count }
	if type_ != kind || entries > (r.length - r.pos) / 4 { return none }
	return count
}

fn (mut r Reader) key() ?string {
	kind, count := r.tag()?
	if kind != 9 { return none }
	bytes := r.take(count)?
	return unsafe { tos(bytes, count) }
}

fn (mut r Reader) integer() ?i64 {
	kind, _ := r.tag()?
	if kind != 4 { return none }
	bytes := r.take(8)?
	return i64(u64(get32(bytes)) | u64(get32(unsafe { bytes + 4 })) << 32)
}

fn (mut r Reader) number() ?u32 {
	value := r.integer()?
	if value < 0 || value > 0xffff_ffff { return none }
	return u32(value)
}

fn (mut r Reader) boolean() ?bool {
	kind, value := r.tag()?
	if kind != 11 || value > 1 { return none }
	return value == 1
}

fn (mut r Reader) skip(depth int) ? {
	if depth == 16 { return none }
	kind, count := r.tag()?
	match kind {
		1, 2 {
			entries := if kind == 1 { count * 2 } else { count }
			if entries > (r.length - r.pos) / 4 { return none }
			for _ in 0 .. entries { r.skip(depth + 1)? }
		}
		4 { r.take(8)? }
		9, 10 { r.take(count)? }
		11 {}
		else { return none }
	}
}

struct Axis {
	active u32
	rate   u32
}

fn (mut r Reader) axis() ?Axis {
	fields := ['Active', 'Total', 'FrontPorch', 'SyncWidth', 'PreciseSyncRate']!
	mut values := [5]u32{}
	mut seen := u32(0)
	count := r.collection(1)?
	for _ in 0 .. count {
		key := r.key()?
		index := fields.index(key)
		if index < 0 {
			r.skip(0)?
			continue
		}
		bit := u32(1) << index
		if seen & bit != 0 { return none }
		seen |= bit
		values[index] = r.number()?
	}
	if seen & 15 != 15 || values[0] == 0 || values[1] > 65535 || values[1] < values[0]
		|| u64(values[2]) + values[3] > values[1] - values[0] {
		return none
	}
	return Axis{values[0], values[4]}
}

fn (mut r Reader) color() ?u32 {
	fields := ['ID', 'Depth', 'DynamicRange', 'EOTF', 'PixelEncoding', 'Colorimetry', 'Score',
		'IsVirtual']!
	count := r.collection(2)?
	mut id := u32(0)
	mut best := i64(-1)
	for _ in 0 .. count {
		entries := r.collection(1)?
		mut values := [8]i64{}
		mut seen := u32(0)
		for _ in 0 .. entries {
			key := r.key()?
			index := fields.index(key)
			if index < 0 {
				r.skip(0)?
				continue
			}
			bit := u32(1) << index
			if seen & bit != 0 { return none }
			seen |= bit
			values[index] = if index == 7 { i64(r.boolean()?) } else { r.integer()? }
		}
		// Full-range SDR RGB. Select the highest firmware score.
		if seen == 255 && values[0] >= 0 && values[0] <= 0xffff_ffff
			&& values[1] >= 8 && values[1] <= 10 && values[2] == 0 && values[3] == 0
			&& values[4] == 0 && values[5] >= 0 && values[5] <= 16 && values[7] == 0
			&& values[6] > best {
			id = u32(values[0])
			best = values[6]
		}
	}
	if best < 0 { return none }
	return id
}

fn (mut r Reader) display_mode() ?DisplayMode {
	fields := ['ID', 'HorizontalAttributes', 'VerticalAttributes', 'ColorModes', 'IsVirtual',
		'IsInterlaced', 'Score']!
	mut seen := u32(0)
	mut horizontal := Axis{}
	mut vertical := Axis{}
	mut timing := u32(0)
	mut color := u32(0)
	count := r.collection(1)?
	for _ in 0 .. count {
		key := r.key()?
		index := fields.index(key)
		if index < 0 {
			r.skip(0)?
			continue
		}
		bit := u32(1) << index
		if seen & bit != 0 { return none }
		seen |= bit
		match index {
			0 { timing = r.number()? }
			1 { horizontal = r.axis()? }
			2 { vertical = r.axis()? }
			3 { color = r.color()? }
			4, 5 {
				if r.boolean()? { return none }
			}
			6 {
				if r.integer()? < 0 { return none }
			}
			else {}
		}
	}
	if seen & 79 != 79 || vertical.rate == 0 { return none }
	return DisplayMode{timing, color, horizontal.active, vertical.active, vertical.rate}
}

// Parse a complete receipt. Malformed entries may be skipped only when their
// serialized extent can still be decoded. Reject ambiguous timing IDs.
pub fn parse_catalog(bytes &u8, length int) ?Catalog {
	if length < 8 || length > max_property || get32(bytes) != 0xd3 { return none }
	// V promotes the mutable receiver to the heap when its address is taken.
	mut r := unsafe { &Reader(C.__builtin_alloca(sizeof(Reader))) }
	unsafe { *r = Reader{ bytes: bytes, length: length, pos: 4 } }
	count := r.collection(2)?
	if count > max_modes { return none }
	mut catalog := Catalog{}
	for _ in 0 .. count {
		start := r.pos
		entry := r.display_mode() or {
			r.pos = start
			r.skip(0)?
			continue
		}
		for index in 0 .. catalog.count {
			if catalog.modes[index].timing == entry.timing { return none }
		}
		catalog.modes[catalog.count] = entry
		catalog.count++
	}
	if length - r.pos > 3 { return none }
	for r.pos < length {
		byte := r.take(1)?
		if unsafe { *byte } != 0 { return none }
	}
	return catalog
}
