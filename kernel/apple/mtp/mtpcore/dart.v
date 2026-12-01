// SPDX-License-Identifier: GPL-2.0-only
// Copyright (c) 2026 Alexander Medvednikov
//
// The IOMMU of the MTP, a DART of the T8110's kind, as Linux drives it: apple-dart.c for
// the registers (apple_dart_hw_reset, apple_dart_setup_translation), io-pgtable-dart.c
// for the tables (both GPL-2.0-only). One stream is the MTP's. It sees the one piece of
// memory it is given, all of it from the start, and nothing else.
//
// Tables are 16 KiB with 8 bytes an entry; whether there are three or four levels, the
// registers say (four above 36 bits of addresses). A DART with fewer bits than the
// window's addresses have ignores those above, as Linux has it.
//
// A locked DART keeps the tables iBoot gave it. Linux would add its own entries to those;
// here it is left alone, and the MTP started all the same: it needs memory only if its
// firmware asks for a buffer that is not in its SRAM.
module mtpcore

pub const dart_page = u64(0x4000)
const page_shift = 14
const index_bits = 11
// What one table of pages covers. All the memory is behind one.
const dart_window_size = u64(0x1000000)
// A root, one below it when there are four levels, the pages' and one more for a window
// that does not start at the beginning of what one table covers.
pub const table_pages = 4

const dart_params1 = u64(0x00)
const dart_params3 = u64(0x08)
const dart_params4 = u64(0x0c)
const dart_tlb_command = u64(0x80)
const dart_error = u64(0x100)
const dart_error_mask = u64(0x104)
const dart_protect = u64(0x200)
const dart_protect_lock = u64(0x208)
const dart_diag_lock = u64(0x210)
const dart_block_error = u64(0x704)
const dart_enable_streams = u64(0xc00)
const dart_tcr = u64(0x1000)
const dart_ttbr = u64(0x1400)
const dart_exception = u64(0x4000)
const dart_stream_error = u64(0x8000)

const tlb_busy = u32(1) << 31
const tlb_flush_stream = u32(1) << 8
const tlb_unlock = u32(4) << 8
const tlb_v2 = u32(1) << 15
const tlb_wait_us = 2000

const tcr_translate = u32(1) << 0
const tcr_four_level = u32(1) << 3
const tcr_mode = u32(0x8b) // remapping and bypass as well

const pte_valid = u64(1)
const pte_address = u64(0x3ffffffc00)
const pte_whole_page = u64(0xfff) << 40

struct Dart {
mut:
	version      u32
	streams      u32
	levels       int
	address_bits u32
	memory_bits  u32
	// Pages of the memory for tables that are used.
	pages u64
	// The MTP's memory is behind it.
	mapped bool
}

@[inline]
fn (c &Core) dart_read(offset u64) u32 {
	return c.read32(c.board.dart + offset)
}

@[inline]
fn (c &Core) dart_write(offset u64, value u32) {
	c.write32(c.board.dart + offset, value)
}

fn (mut c Core) translate() bool {
	c.stage = .translation
	if c.dart_read(dart_protect) & 1 != 0 {
		c.note(.locked, u64(c.dart_read(dart_protect)), 0, 0)
		return true
	}
	if !c.dart_identify() || !c.dart_reset() || !c.dart_fill() || !c.dart_attach() {
		return false
	}
	c.dart.mapped = true
	c.note(.translation, u64(c.dart.version), u64(c.dart.levels), c.board.dva)
	return true
}

fn (mut c Core) dart_identify() bool {
	params := c.dart_read(dart_params1)
	if (params >> 24) & 0xf != page_shift {
		return c.fail('the page size of the DART', c.board.dart + dart_params1, u64(params))
	}
	widths := c.dart_read(dart_params3)
	c.dart.address_bits = (widths >> 16) & 0x3f
	c.dart.memory_bits = (widths >> 24) & 0x3f
	c.dart.version = widths & 0xffff
	c.dart.streams = c.dart_read(dart_params4) & 0x1ff
	if c.dart.address_bits < 32 || c.dart.memory_bits < 32 || c.dart.memory_bits > 42
		|| c.dart.streams <= c.board.stream || c.dart.streams > 256 {
		return c.fail('no DART that is known', c.board.dart + dart_params3, u64(widths))
	}
	if c.dart.version >= 0x0202
		&& c.board.dart_span < dart_stream_error + 0x40 * u64(c.dart.streams) {
		return c.fail('the registers of the DART end too soon', c.board.dart + dart_params4,
			u64(c.dart.streams))
	}
	if (c.board.tables_address + c.board.tables_size) >> c.dart.memory_bits != 0
		|| (c.board.memory_address + c.board.memory_size) >> c.dart.memory_bits != 0 {
		return c.fail('memory the DART does not reach', c.board.dart + dart_params3, u64(widths))
	}
	// The window must not wrap where the DART's addresses end.
	last := c.board.dva + c.board.memory_size - 1
	if (c.board.dva ^ last) >> c.dart.address_bits != 0 {
		return c.fail('a window the DART has not', c.board.dart + dart_params3, u64(widths))
	}
	c.dart.levels = if c.dart.address_bits > 36 { 4 } else { 3 }
	return true
}

// Take it over with every stream closed, and flush it.
fn (mut c Core) dart_reset() bool {
	for stream in 0 .. c.dart.streams {
		c.dart_write(dart_tcr + u64(4 * stream), 0)
	}
	for stream in 0 .. c.dart.streams {
		c.dart_write(dart_ttbr + u64(4 * stream), 0)
	}
	// Streams are kept apart by their control registers: all are enabled.
	c.dart_enable()
	if c.dart.version >= 0x0202 {
		c.dart_drain()
		if c.dart_read(dart_diag_lock) & 2 != 0 && !c.dart_command(tlb_unlock) {
			return false
		}
	} else {
		c.dart_write(dart_error, c.dart_read(dart_error))
	}
	c.dart_write(dart_error_mask, 0)
	for stream in 0 .. c.dart.streams {
		if !c.dart_flush(stream) {
			return false
		}
	}
	return true
}

fn (c &Core) dart_enable() {
	for word in 0 .. (c.dart.streams + 31) / 32 {
		c.dart_write(dart_enable_streams + u64(4 * word), 0xffffffff)
	}
}

// What it had against anybody before: acknowledged.
fn (c &Core) dart_drain() {
	mut drained := false
	for word in 0 .. (c.dart.streams + 31) / 32 {
		pending := c.dart_read(dart_exception + u64(4 * word))
		if pending != 0 {
			c.dart_write(dart_exception + u64(4 * word), pending)
			drained = true
		}
	}
	if drained {
		c.sync()
		c.dart_read(dart_exception)
	}
	if c.dart.version >= 0x0203 {
		c.dart_read(dart_block_error)
	}
}

fn (mut c Core) dart_idle(what string) bool {
	start := c.now()
	for {
		value := c.dart_read(dart_tlb_command)
		if value & tlb_busy == 0 {
			return true
		}
		if c.now() - start >= tlb_wait_us {
			return c.fail(what, c.board.dart + dart_tlb_command, u64(value))
		}
		c.hw.delay_us(c.hw.context, 1)
	}
	return false
}

fn (mut c Core) dart_command(command u32) bool {
	if !c.dart_idle('the DART is busy') {
		return false
	}
	c.sync()
	c.dart_write(dart_tlb_command, command)
	return c.dart_idle('the DART does not flush')
}

fn (mut c Core) dart_flush(stream u32) bool {
	return c.dart_command(tlb_flush_stream | stream | if c.dart.version >= 0x0202 {
		tlb_v2
	} else {
		u32(0)
	})
}

// A fresh table, as the DART addresses it.
fn (mut c Core) new_table() u64 {
	address := c.board.tables_address + c.dart.pages * dart_page
	c.dart.pages++
	return address
}

fn (c &Core) table(address u64) &u64 {
	return unsafe { &u64(&u8(c.board.tables) + (address - c.board.tables_address)) }
}

fn table_entry(address u64) u64 {
	return ((address >> 4) & pte_address) | pte_valid
}

// All of the memory, readable, writable and cached: the MTP's accesses are coherent.
fn (mut c Core) dart_fill() bool {
	b := unsafe { &c.board }
	clear_memory(b.tables, u64(table_pages) * dart_page)
	clear_memory(b.memory, b.memory_size)
	c.dart.pages = 0
	root := c.new_table()
	mask := (u64(1) << c.dart.address_bits) - 1
	for offset := u64(0); offset < b.memory_size; offset += dart_page {
		address := (b.dva + offset) & mask
		mut table := root
		for level := c.dart.levels - 2; level > 0; level-- {
			index := (address >> (page_shift + index_bits * level)) & 0x7ff
			mut entries := c.table(table)
			if unsafe { entries[index] } & pte_valid == 0 {
				if c.dart.pages >= u64(table_pages) {
					return c.fail('no memory for the tables of the DART', 0, c.dart.pages)
				}
				unsafe {
					entries[index] = table_entry(c.new_table())
				}
			}
			table = (unsafe { entries[index] } & pte_address) << 4
		}
		mut pages := c.table(table)
		unsafe {
			pages[(address >> page_shift) & 0x7ff] = table_entry(b.memory_address + offset) | pte_whole_page
		}
	}
	return true
}

// Let the MTP's stream see the tables.
fn (mut c Core) dart_attach() bool {
	root := u32((c.board.tables_address >> page_shift) << 2) | 1
	control := tcr_translate | if c.dart.levels == 4 { tcr_four_level } else { u32(0) }
	ttbr := c.board.dart + dart_ttbr + 4 * u64(c.board.stream)
	tcr := c.board.dart + dart_tcr + 4 * u64(c.board.stream)
	c.sync()
	c.dart_enable()
	c.write32(ttbr, root)
	if c.read32(ttbr) != root {
		return c.fail('the root of the stream', ttbr, u64(c.read32(ttbr)))
	}
	c.write32(tcr, control)
	if c.read32(tcr) & tcr_mode != control {
		return c.fail('the control of the stream', tcr, u64(c.read32(tcr)))
	}
	return c.dart_flush(c.board.stream)
}
