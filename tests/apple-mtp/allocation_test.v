// SPDX-License-Identifier: GPL-2.0-only
// Copyright (c) 2026 Alexander Medvednikov
//
// What the driver does over and over takes no memory. Run without the sanitizers, whose
// own memory would be counted.
module main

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
	mut r := rig.typing()
	r.m.tracing = false
	r.m.hid.logging = false
	r.m.mtp.logging = false
	down := rig.keys(2, [u8(4), 5, 6], true, false)
	up := rig.keys(0, [], false, false)
	pin := [u8(0xa0), 3, 13, 0, 3]
	noise := []u8{len: 50, init: u8(index * 11)}
	touch := []u8{len: 700, init: u8(index)}
	r.typed = []u8{cap: 4096}
	r.told.clear()
	// It is told of eight pins, and no more.
	for _ in 0 .. 8 {
		r.m.ask_pin(pin)
		for _ in 0 .. 4 {
			r.poll()
			r.m.pass(1000)
		}
	}
	mut counted := 0
	mut typed := 0
	_ = blocks()
	before := blocks()
	for i in 0 .. 20000 {
		r.m.report(2, if i % 3 == 0 { down } else { up })
		if i % 5 == 0 {
			r.m.report(1, touch)
		}
		if i % 7 == 0 {
			r.m.ask_pin(pin)
			counted++
		}
		if i % 11 == 0 {
			r.m.push_bytes(noise)
		}
		r.m.mtp_notify(0x0050_0000_0000_0000 | u64(i % 16), 2)
		r.mode = i32(i % 4)
		typed += r.poll()
		r.typed.clear()
		r.m.pass(1000)
	}
	after := blocks()
	assert after == before
	assert typed > 20000 && r.m.hid.pins_answered > 2000
	assert !r.core.dead
	assert r.good()
	// A crash takes none either.
	r.m.mtp_crash()
	start := blocks()
	r.poll()
	assert blocks() == start
	assert r.core.dead
}
