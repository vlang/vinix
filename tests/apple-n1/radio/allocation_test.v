// SPDX-License-Identifier: GPL-2.0-only
// Copyright (c) 2026 Alexander Medvednikov
//
// What the driver does over and over takes no memory. Run without the sanitizers, whose
// own memory would be counted.
module main

import chip
import rig

#include <malloc/malloc.h>

struct C.malloc_statistics_t {
	blocks_in_use u32
	size_in_use   uint
}

fn C.malloc_default_zone() voidptr
fn C.malloc_zone_statistics(voidptr, &C.malloc_statistics_t)

fn blocks() u32 {
	mut statistics := C.malloc_statistics_t{}
	C.malloc_zone_statistics(C.malloc_default_zone(), unsafe { &statistics })
	return statistics.blocks_in_use
}

fn test_nothing_is_allocated() {
	mut t := rig.booted()
	t.up(chip.wpa2('Net', 'password', 1, 1, 36))
	mut c := t.chip
	mut r := t.radio
	c.strict = false
	c.quiet = true
	frame := rig.frame([u8(0x20), 1, 2, 3, 4, 5], c.mac, 1000, 1)
	mut out := []u8{len: 1514}
	mut status := []u8{len: 256}
	mut networks := []u8{len: 1552}
	received := c.dma(1, c.window + 0x240000, 2048 * 32)
	posted := c.dma(1, c.window + 0x520000, 2048 * 16)
	buffers := c.dma(1, c.window + 0x1000000, 2048 * 4096)
	sent := c.dma(1, c.window + 0x200000, 2048 * 32)
	_ = blocks()
	before := blocks()
	for i in 0 .. 20000 {
		// A frame into the buffer of the descriptor that is next, and its completion.
		slot := i % 2048
		unsafe {
			cookie := u16(posted[slot * 16 + 12]) | u16(posted[slot * 16 + 13]) << 8
			C.memcpy(buffers + (int(cookie) - 1) * 4096, frame.data, 1000)
			e := received + slot * 32
			C.memset(e, 0, 32)
			e[2] = 12
			e[4] = u8(cookie)
			e[5] = u8(cookie >> 8)
			e[6] = u8(1000 & 0xff)
			e[7] = 1000 >> 8
			e[12] = 0x80
		}
		c.set_index(1, 12, u16((slot + 1) % 2048))
		c.set_index(0, 207, u16((slot + 1) % 2048))
		if r.poll() != 1 || r.read(out.data, 1514) != 1000 || r.send(frame.data, 1000) != 0 {
			assert false, 'round ${i}'
		}
		// One that was sent.
		unsafe {
			e := sent + slot * 32
			C.memset(e, 0, 32)
			e[2] = 25
			e[4] = u8(slot + 1)
			e[5] = u8((slot + 1) >> 8)
		}
		c.set_index(1, 25, u16((slot + 1) % 2048))
		c.set_index(0, 192, u16((slot + 1) % 2048))
		if r.poll() != 0 || r.read(out.data, 1514) != 0 || r.status(status.data) != 0
			|| r.networks(networks.data) != 0 || r.state() != 5 {
			assert false, 'round ${i}'
		}
	}
	after := blocks()
	assert after == before
	assert chip.le(status, 16, 8) == 20000 && chip.le(status, 24, 8) == 20000
}
