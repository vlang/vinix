// SPDX-License-Identifier: GPL-2.0-only
// Copyright (c) 2026 Alexander Medvednikov
//
// What takes apart the bytes of the device, given them in memory that is exactly as long
// as they are. In the driver they are in a buffer that is longer, where reading beyond
// them would be seen by nobody; here the address sanitizer sees it.
//
// The files beside this one are links to the kernel's.
module radio

import apple.n1.bus
import rand

fn C.malloc(uint) voidptr
fn C.free(voidptr)

fn inside_now(_ voidptr) u64 {
	return 1000000
}

fn inside_radio() &Radio {
	mac := [u8(2), 0, 0, 0, 0, 1]!
	return new(bus.Bus{ now_us: inside_now }, unsafe { &mac[0] })
}

struct Exact {
	p    &u8 = unsafe { nil }
	size u32
}

fn exact(bytes []u8) Exact {
	// One byte at least, for a sanitizer does not mind a pointer to nothing.
	p := unsafe { &u8(C.malloc(uint(bytes.len))) }
	if bytes.len != 0 {
		unsafe { C.memcpy(voidptr(p), bytes.data, uint(bytes.len)) }
	}
	return Exact{p, u32(bytes.len)}
}

fn (e &Exact) free() {
	unsafe { C.free(voidptr(e.p)) }
}

fn pick(mut source rand.PRNG, n int) int {
	return source.intn(n) or { 0 }
}

fn inside_rsn() []u8 {
	return [u8(1), 0, 0, 0x0f, 0xac, 4, 1, 0, 0, 0x0f, 0xac, 4, 2, 0, 0, 0x0f, 0xac, 2, 0, 0x0f,
		0xac, 8, 0xcc, 0, 1, 0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15, 16, 0, 0x0f,
		0xac, 6]
}

fn test_rsn_elements() {
	whole := inside_rsn()
	e := exact(whole)
	assert rsn_flags(e.p, e.size) == rsn_psk | rsn_sae | rsn_pairwise | rsn_group | rsn_capable | rsn_required | rsn_bip
	e.free()
	// Cut off anywhere, and with every count there is at either place of one.
	for size in 0 .. whole.len + 1 {
		short := exact(whole[..size])
		rsn_flags(short.p, short.size)
		short.free()
		for at in [6, 12, 24] {
			for count in 0 .. 300 {
				mut other := whole[..size].clone()
				if at + 1 < size {
					other[at] = u8(count)
					other[at + 1] = if count > 290 { u8(0xff) } else { u8(count >> 8) }
				}
				o := exact(other)
				rsn_flags(o.p, o.size)
				o.free()
			}
		}
	}
	mut source := rand.new_default()
	source.seed([u32(1), 2])
	for _ in 0 .. 20000 {
		mut other := whole[..pick(mut source, whole.len + 1)].clone()
		for _ in 0 .. 1 + pick(mut source, 3) {
			if other.len != 0 {
				other[pick(mut source, other.len)] = u8(pick(mut source, 5))
			}
		}
		o := exact(other)
		rsn_flags(o.p, o.size)
		o.free()
	}
}

fn test_he_operation_elements() {
	for size in 0 .. 20 {
		for flags in 0 .. 8 {
			mut body := []u8{len: size, init: 37}
			for i in 0 .. 4 {
				if i < size {
					body[i] = u8([u32(0), 0x4000, 0x8000, 0xc000, 0x20000, 0x24000, 0x28000, 0x2c000][flags] >> (8 * i))
				}
			}
			e := exact(body)
			needs := 6 + [0, 3, 1, 4][flags & 3] + 5
			assert he_channel(e.p, e.size) == if flags >= 4 && size >= needs {
				u8(37)
			} else {
				u8(0)
			}
			e.free()
		}
	}
}

fn test_neighbour_reports() {
	mut source := rand.new_default()
	source.seed([u32(3), 4])
	mut r := inside_radio()
	for _ in 0 .. 20000 {
		mut body := []u8{len: pick(mut source, 40), init: u8(source.u32())}
		for i in 0 .. body.len {
			if i % 5 != 2 {
				body[i] &= 0x1f
			}
		}
		e := exact(body)
		r.neighbours(e.p, e.size)
		e.free()
	}
}

fn test_capabilities() {
	mut source := rand.new_default()
	source.seed([u32(5), 6])
	mut whole := [u8(45), 0, 4, 0, 1, 2, 3, 4, 255, 0, 25, 0, 255, 23, 35]
	whole << []u8{len: 22, init: 1}
	e := exact(whole)
	assert high_efficiency(e.p, e.size)
	e.free()
	for size in 0 .. whole.len {
		short := exact(whole[..size])
		assert !high_efficiency(short.p, short.size)
		short.free()
	}
	for _ in 0 .. 20000 {
		mut other := whole[..pick(mut source, whole.len + 1)].clone()
		if other.len != 0 {
			other[pick(mut source, other.len)] = u8(source.u32())
			other[pick(mut source, other.len)] = 0
		}
		o := exact(other)
		high_efficiency(o.p, o.size)
		o.free()
	}
}

fn inside_beacon() []u8 {
	mut b := []u8{len: 0x60, init: 0xc0}
	b << [u8(0x80), 0, 0, 0]
	b << []u8{len: 6, init: 0xff}
	b << [u8(2), 1, 2, 3, 4, 5, 2, 1, 2, 3, 4, 5, 0, 0]
	b << []u8{len: 8}
	b << [u8(100), 0, 0x11, 0, 0, 3, `N`, `e`, `t`, 3, 1, 6, 61, 22, 6]
	b << []u8{len: 21}
	b << [u8(48), u8(inside_rsn().len)]
	b << inside_rsn()
	b << [u8(201), 17, 0, 13, 131, 29]
	b << []u8{len: 13, init: 3}
	b << [u8(255), 15, 36, 0, 0x40, 2, 0, 0xfc, 0xff, 9, 9, 9, 37, 0, 0, 0, 6]
	b << [u8(221), 7, 0, 0x50, 0xf2, 2, 1, 1, 0]
	return b
}

fn test_beacons() {
	mut source := rand.new_default()
	source.seed([u32(7), 8])
	mut r := inside_radio()
	r.scanning = true
	whole := inside_beacon()
	e := exact(whole)
	r.beacon(e.p, e.size)
	e.free()
	assert r.bss_count == 1 && r.bss[0].ssid_size == 3 && r.bss[0].channel == 6
	assert r.bss[0].flags & bss_wmm != 0 && r.bss[0].flags & rsn_sae != 0
	assert r.reported[7]
	for size in 0 .. whole.len {
		short := exact(whole[..size])
		r.beacon(short.p, short.size)
		short.free()
	}
	for _ in 0 .. 60000 {
		mut other := whole[..0x60 + 36 + pick(mut source, whole.len - 0x60 - 35)].clone()
		for _ in 0 .. 1 + pick(mut source, 4) {
			at := if pick(mut source, 4) == 0 {
				pick(mut source, other.len)
			} else {
				0x60 + 36 + pick(mut source, other.len - 0x60 - 36 + 1)
			}
			if at < other.len {
				other[at] = if pick(mut source, 2) == 0 {
					u8(source.u32())
				} else {
					u8(pick(mut source, 40))
				}
			}
		}
		o := exact(other)
		r.beacon(o.p, o.size)
		o.free()
		assert r.bss_count <= 96
	}
	assert r.bss_count == 96
	for i in 0 .. 96 {
		assert r.bss[i].ssid_size <= 32 && r.bss[i].rssi < 0 && r.bss[i].rssi >= -127
		assert plan_index(r.bss[i].band, r.bss[i].channel) < plan_size
	}
}

// Nothing of the driver's is changed by a beacon of nobody it knows, outside a scan.
fn test_a_beacon_without_a_place() {
	mut r := inside_radio()
	mut before := []u8{len: int(sizeof(Radio))}
	unsafe { C.memcpy(before.data, voidptr(r), sizeof(Radio)) }
	e := exact(inside_beacon())
	r.beacon(e.p, e.size)
	e.free()
	// The neighbours it tells of are of no use outside a scan either, but are noted.
	for i in 0 .. 59 {
		r.reported[i] = false
	}
	assert unsafe { C.memcmp(before.data, voidptr(r), sizeof(Radio)) } == 0
	// Nor by one that is weaker than all of a full list.
	r.scanning = true
	r.bss_count = 96
	for i in 0 .. 96 {
		r.bss[i].rssi = -20
	}
	unsafe { C.memcpy(before.data, voidptr(r), sizeof(Radio)) }
	o := exact(inside_beacon())
	r.beacon(o.p, o.size)
	o.free()
	for i in 0 .. 59 {
		r.reported[i] = false
	}
	assert unsafe { C.memcmp(before.data, voidptr(r), sizeof(Radio)) } == 0
}

fn test_firmware_tables() {
	mut source := rand.new_default()
	source.seed([u32(9), 10])
	mut image := []u8{len: 0x30 + 16 * 3}
	for i, b in 'rkosftab'.bytes() {
		image[0x20 + i] = b
	}
	put32(image.data, 0x28, 3)
	for i, name in ['aciw', '2ftb', 'ccaf'] {
		for j, b in name.bytes() {
			image[0x30 + 16 * i + j] = b
		}
	}
	mut second := []u8{len: 0x50}
	for i, b in 'rkosftab'.bytes() {
		second[0x20 + i] = b
	}
	put32(second.data, 0x28, 2)
	put32(second.data, 0x34, 0x100)
	put32(second.data, 0x38, 0x2000)
	put32(second.data, 0x44, 0x2100)
	put32(second.data, 0x48, 0x700)
	put32(image.data, 0x34, 0x60)
	put32(image.data, 0x38, 8)
	put32(image.data, 0x44, u32(image.len))
	put32(image.data, 0x48, u32(second.len))
	put32(image.data, 0x54, u32(image.len))
	put32(image.data, 0x58, 8)
	image << second
	put32(image.data, 0x10, u32(image.len))
	put32(image.data, 0x14, 16)
	image << []u8{len: 16}
	e := exact(image)
	assert image_valid(e.p, e.size)
	offset, length := table_entry(e.p, e.size, tag_second)
	assert offset == 0x60 && length == 0x50
	assert second_table_needs(unsafe { e.p + offset }, length) == 0x2800
	e.free()
	for size in 0 .. image.len {
		short := exact(image[..size])
		assert !image_valid(short.p, short.size)
		table_entry(short.p, short.size, tag_second)
		short.free()
	}
	for _ in 0 .. 60000 {
		mut other := image[..pick(mut source, image.len + 1)].clone()
		for _ in 0 .. 1 + pick(mut source, 3) {
			if other.len != 0 {
				at := pick(mut source, other.len)
				other[at] = if pick(mut source, 2) == 0 {
					u8(source.u32())
				} else {
					u8(pick(mut source, 4))
				}
			}
		}
		o := exact(other)
		image_valid(o.p, o.size)
		o.free()
	}
}

fn test_indices_are_inside_their_arrays() {
	c := Context{
		page:  bus.Memory{
			cpu:     unsafe { C.malloc(0x78) }
			address: 0x4000
			size:    0x78
		}
		index: [u32(0x70), 0x72, 0x74, 0x76]!
		count: [u32(1), 1, 1, 1]!
	}
	for array in 0 .. 4 {
		for which in [u32(1), 2, 100, 0xffffffff] {
			assert c.read(array, which) == 0
			c.write(array, which, 1)
		}
		c.write(array, 0, u16(array + 7))
		assert c.read(array, 0) == array + 7
	}
	unsafe { C.free(c.page.cpu) }
}
