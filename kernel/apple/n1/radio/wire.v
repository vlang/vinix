// SPDX-License-Identifier: GPL-2.0-only
// Copyright (c) 2026 Alexander Medvednikov
//
// How bytes are read from and written to the memory shared with the N1, and how the
// driver's own copies of them are taken apart.
//
// The device may change that memory at any time, so each word of it is read once, by a
// volatile access, and everything longer than a word is copied before it is looked at.
module radio

#include <string.h>

fn C.memcpy(voidptr, voidptr, uint) voidptr
fn C.memset(voidptr, i32, uint) voidptr
fn C.memcmp(voidptr, voidptr, uint) i32

struct Cell8 {
mut:
	volatile value u8
}

struct Cell16 {
mut:
	volatile value u16
}

// Shared memory.

@[inline]
fn peek8(base &u8, at u32) u8 {
	return unsafe { (&Cell8(u64(base) + at)).value }
}

// `at` is even: the 16 bits are one access, which an index must be.
@[inline]
fn peek16(base &u8, at u32) u16 {
	return unsafe { (&Cell16(u64(base) + at)).value }
}

fn peek32(base &u8, at u32) u32 {
	return u32(peek8(base, at)) | u32(peek8(base, at + 1)) << 8 | u32(peek8(base, at + 2)) << 16 | u32(peek8(base, at + 3)) << 24
}

@[inline]
fn poke16(base &u8, at u32, value u16) {
	unsafe {
		(&Cell16(u64(base) + at)).value = value
	}
}

// Both kinds of memory: what is written to the shared one is not looked at by the device
// before the index that covers it is.

fn put16(base &u8, at u32, value u16) {
	unsafe {
		base[at] = u8(value)
		base[at + 1] = u8(value >> 8)
	}
}

fn put32(base &u8, at u32, value u32) {
	put16(base, at, u16(value))
	put16(base, at + 2, u16(value >> 16))
}

fn put64(base &u8, at u32, value u64) {
	put32(base, at, u32(value))
	put32(base, at + 4, u32(value >> 32))
}

// The driver's own memory.

fn get16(base &u8, at u32) u16 {
	return unsafe { u16(base[at]) | u16(base[at + 1]) << 8 }
}

fn get32(base &u8, at u32) u32 {
	return u32(get16(base, at)) | u32(get16(base, at + 2)) << 16
}

// The order 802.11 writes cipher and key suites in.
fn get32_big(base &u8, at u32) u32 {
	return unsafe { u32(base[at]) << 24 | u32(base[at + 1]) << 16 | u32(base[at + 2]) << 8 | u32(base[at + 3]) }
}

fn put32_big(base &u8, at u32, value u32) {
	unsafe {
		base[at] = u8(value >> 24)
		base[at + 1] = u8(value >> 16)
		base[at + 2] = u8(value >> 8)
		base[at + 3] = u8(value)
	}
}

fn same(a &u8, b &u8, size u32) bool {
	return C.memcmp(voidptr(a), voidptr(b), size) == 0
}

@[inline]
fn low(value u64) u32 {
	return u32(value)
}

@[inline]
fn high(value u64) u32 {
	return u32(value >> 32)
}

fn align(value u64, to u64) u64 {
	return (value + to - 1) & ~(to - 1)
}
