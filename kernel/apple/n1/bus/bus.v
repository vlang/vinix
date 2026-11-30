// SPDX-License-Identifier: GPL-2.0-only
// Copyright (c) 2026 Alexander Medvednikov
//
// What the driver of Apple's N1 (Wi-Fi and Bluetooth of the M5) needs of whatever the
// chip is plugged into. apple/n1/radio is written against this and nothing else, and
// apple/n1/board is it on an M5; the test of the former is another.
module bus

// The PCI functions of the N1. Only Control is there until its firmware runs.
pub const control = 0
pub const alpha = 1 // Wi-Fi
pub const beta = 2 // Bluetooth

// Memory a function reaches by itself, at `address` as it sees it. It is coherent, zero
// when given, aligned to 16 KiB, and never given back: what the chip was told of it may
// write to for as long as the machine is on.
pub struct Memory {
pub:
	cpu     voidptr
	address u64
	size    u64 // 0: there is none
}

pub struct Bus {
pub mut:
	context voidptr
	// Configuration space, and the registers behind BAR 0.
	config_read32  fn (voidptr, int, u32) u32      = unsafe { nil }
	config_write32 fn (voidptr, int, u32, u32)     = unsafe { nil }
	read32         fn (voidptr, int, u32) u32      = unsafe { nil }
	write32        fn (voidptr, int, u32, u32)     = unsafe { nil }
	allocate       fn (voidptr, int, u64) Memory   = unsafe { nil }
	// Whether a function may reach memory at all. False if it did not take, or, taken
	// away, if what it had outstanding did not end.
	master fn (voidptr, int, bool) bool = unsafe { nil }
	// Control alone is there and has been told all it must know: the link is taken
	// down, the port reset and the link trained anew, after which Control answers as
	// before. 0, or what went wrong.
	cycle fn (voidptr) int = unsafe { nil }
	// Alpha and Beta, which are there now: their BARs, their way to memory, their
	// answering to reads. 0, or what went wrong.
	enumerate fn (voidptr) int = unsafe { nil }
	// Everything written to memory before is seen before what is written after, and
	// everything read from it before was read before what is read after: the driver
	// looks at what an index or a mark of the device's covers only after one of these.
	// Not a barrier of writes only (dmb oshst), then: dmb osh, or dsb.
	barrier fn (voidptr) = unsafe { nil }
	now_us  fn (voidptr) u64 = unsafe { nil }
	// May let other threads run.
	wait_us fn (voidptr, u32) = unsafe { nil }
}
