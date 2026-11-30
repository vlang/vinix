// SPDX-License-Identifier: GPL-2.0-only
// Copyright (c) 2026 Alexander Medvednikov
//
// The IOMMU of the port, a DART of the T8110's kind, as Linux drives it: apple-dart.c
// for the registers, io-pgtable-dart.c (both GPL-2.0-only) for the tables. It answers
// only while the port is clocked: with the port down a read of it is an SError.
//
// The N1's functions share one set of tables, as they do in Linux, which finds no access
// control between them and puts them into one group. What is not translated, the streams
// of nobody included, reaches nothing. Tables are 16 KiB with 8 bytes an entry; whether
// there are three or four levels, the registers say (four above 36 bits of addresses).
// Addresses to the N1 are taken from below 4 GiB, where Linux puts them, above the BARs'
// window and well below the address MSIs are told by (0xfffff000).
module port

pub const dma_first = u64(0xc0000000)
pub const dma_end = u64(0xf0000000)
pub const dma_page = u64(0x4000)
const page_shift = 14
const index_bits = 11

// A root, one table below it when there are four levels, those that hold the pages, and
// the one of the pages for messages.
pub const table_pages = int((dma_end - dma_first) >> (page_shift + index_bits)) + 3

const dart_params1 = u64(0x00)
const dart_params3 = u64(0x08)
const dart_params4 = u64(0x0c)
const dart_tlb_cmd = u64(0x80)
const dart_error_mask = u64(0x104)
const dart_protect = u64(0x200)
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

const tcr_translate = u32(1) << 0
const tcr_four_level = u32(1) << 3
const tcr_mode = u32(0x8b) // remapping and bypass as well

const pte_valid = u64(1)
const pte_address = u64(0x3ffffffc00)
const pte_whole_page = u64(0xfff) << 40

struct Dart {
mut:
	levels       int
	version      u32
	streams      u32
	address_bits u32
	// Bytes of the memory for tables that are used.
	used u64
	// Where the next address is taken from.
	next u64
}

@[inline]
fn (p &Port) dart_read(offset u64) u32 {
	return p.read32(p.board.dart + offset)
}

@[inline]
fn (p &Port) dart_write(offset u64, value u32) {
	p.write32(p.board.dart + offset, value)
}

fn (p &Port) tables_valid() bool {
	b := unsafe { &p.board }
	return b.tables != unsafe { nil } && u64(b.tables) & 7 == 0 && b.tables_address != 0
		&& b.tables_address & (dma_page - 1) == 0 && b.tables_size >= u64(table_pages) * dma_page
}

// The stream of a function: the N1's are 1, 2 and 3 (the mappers below dart-apcie0).
@[inline]
pub fn stream_of(function int) u32 {
	return u32(function) + 1
}

// A fresh table, as the DART addresses it, or 0.
fn (mut p Port) new_table() u64 {
	if p.dart.used + dma_page > p.board.tables_size {
		return 0
	}
	address := p.board.tables_address + p.dart.used
	p.dart.used += dma_page
	return address
}

fn (p &Port) table(address u64) &u64 {
	return unsafe { &u64(&u8(p.board.tables) + (address - p.board.tables_address)) }
}

fn table_entry(address u64) u64 {
	return ((address >> 4) & pte_address) | pte_valid
}

// All of the page, readable, writable and cached: the N1's memory is coherent.
fn page_entry(address u64) u64 {
	return table_entry(address) | pte_whole_page
}

// Find out what it is, take it over with every stream closed, and flush it.
fn (mut p Port) dart_reset() bool {
	p.stage = .translation
	if p.dart_read(dart_protect) & 1 != 0 {
		return p.fail('the DART is locked', p.board.dart + dart_protect, p.dart_read(dart_protect))
	}
	params := p.dart_read(dart_params1)
	if (params >> 24) & 0xf != page_shift {
		return p.fail('the page size of the DART', p.board.dart + dart_params1, params)
	}
	widths := p.dart_read(dart_params3)
	address_bits := (widths >> 16) & 0x3f
	memory_bits := (widths >> 24) & 0x3f
	p.dart.version = widths & 0xffff
	p.dart.streams = p.dart_read(dart_params4) & 0x1ff
	if address_bits < 32 || memory_bits < 32 || memory_bits > 42 || p.dart.streams <= stream_of(functions - 1)
		|| p.dart.streams > 256 {
		return p.fail('no DART that is known', p.board.dart + dart_params3, widths)
	}
	p.dart.address_bits = memory_bits
	p.dart.levels = if address_bits > 36 { 4 } else { 3 }
	if p.dart.version >= 0x0202
		&& p.board.dart_span < dart_stream_error + 0x40 * u64(p.dart.streams) {
		return p.fail('the registers of the DART end too soon', p.board.dart + dart_params4,
			p.dart.streams)
	}
	for stream in 0 .. p.dart.streams {
		p.dart_write(dart_tcr + u64(4 * stream), 0)
	}
	for stream in 0 .. p.dart.streams {
		p.dart_write(dart_ttbr + u64(4 * stream), 0)
	}
	// Streams are kept apart by their control registers: all are enabled.
	for word in 0 .. (p.dart.streams + 31) / 32 {
		p.dart_write(dart_enable_streams + u64(4 * word), 0xffffffff)
	}
	if p.dart.version >= 0x0202 {
		p.dart_drain()
		if p.dart_read(dart_diag_lock) & 2 != 0 && !p.dart_command(tlb_unlock) {
			return false
		}
	}
	p.dart_write(dart_error_mask, 0)
	for stream in 0 .. p.dart.streams {
		if !p.dart_flush(stream) {
			return false
		}
	}
	p.dart.next = dma_first
	root := p.new_table()
	if root == 0 {
		return p.fail('no memory for the tables of the DART', 0, 0)
	}
	if p.dart.levels == 4 {
		second := p.new_table()
		// Everything given out is below 4 GiB, so behind the root's first entry.
		mut entries := p.table(root)
		unsafe {
			entries[0] = table_entry(second)
		}
	}
	return true
}

// What it had against anybody before: acknowledged.
fn (mut p Port) dart_drain() {
	mut drained := false
	for word in 0 .. (p.dart.streams + 31) / 32 {
		pending := p.dart_read(dart_exception + u64(4 * word))
		if pending != 0 {
			p.dart_write(dart_exception + u64(4 * word), pending)
			drained = true
		}
	}
	if drained {
		p.hw.barrier(p.hw.context)
		p.dart_read(dart_exception)
	}
	if p.dart.version >= 0x0203 {
		p.dart_read(dart_block_error)
	}
}

fn (mut p Port) dart_command(command u32) bool {
	address := p.board.dart + dart_tlb_cmd
	if !p.wait_clear('the DART is busy', address, tlb_busy, 2000) {
		return false
	}
	p.hw.barrier(p.hw.context)
	p.write32(address, command)
	return p.wait_clear('the DART does not flush', address, tlb_busy, 2000)
}

fn (mut p Port) dart_flush(stream u32) bool {
	return p.dart_command(tlb_flush_stream | stream | if p.dart.version >= 0x0202 {
		tlb_v2
	} else {
		u32(0)
	})
}

@[inline]
fn (p &Port) stream_control() u32 {
	return tcr_translate | if p.dart.levels == 4 { tcr_four_level } else { u32(0) }
}

// Let a function's stream see the shared tables.
fn (mut p Port) dart_attach(function int) bool {
	p.stage = .translation
	stream := stream_of(function)
	root := u32((p.board.tables_address >> page_shift) << 2) | 1
	control := p.stream_control()
	ttbr := p.board.dart + dart_ttbr + u64(4 * stream)
	tcr := p.board.dart + dart_tcr + u64(4 * stream)
	p.hw.barrier(p.hw.context)
	if !p.put('the root of a stream', ttbr, root, 0xffffffff)
		|| !p.put('the control of a stream', tcr, control, tcr_mode) || !p.dart_flush(stream) {
		return false
	}
	p.function[function].attached = true
	return true
}

// Addresses for `size` bytes of the functions' memory, or 0: whole pages, and aligned to
// the power of two that holds them (to 64 MiB at most), as Linux's are.
pub fn (mut p Port) reserve(size u64) u64 {
	if !p.ready || size == 0 || size > dma_end - dma_first {
		return 0
	}
	length := (size + dma_page - 1) & ~(dma_page - 1)
	mut alignment := dma_page
	for alignment < length && alignment < 0x4000000 {
		alignment <<= 1
	}
	first := (p.dart.next + alignment - 1) & ~(alignment - 1)
	if first + length > dma_end {
		return 0
	}
	p.dart.next = first + length
	return first
}

// One page of the functions' memory. publish() makes it known to the DART.
pub fn (mut p Port) map_page(address u64, physical u64) bool {
	if !p.ready || address < dma_first || address >= dma_end {
		return false
	}
	return p.install(address, physical)
}

fn (mut p Port) install(address u64, physical u64) bool {
	if address & (dma_page - 1) != 0 || physical & (dma_page - 1) != 0
		|| physical >> p.dart.address_bits != 0 {
		return false
	}
	mut slots := p.table(p.board.tables_address + if p.dart.levels == 4 { dma_page } else { u64(0) })
	high := (address >> (page_shift + index_bits)) & 0x7ff
	low := (address >> page_shift) & 0x7ff
	unsafe {
		if slots[high] & pte_valid == 0 {
			fresh := p.new_table()
			if fresh == 0 {
				return false
			}
			slots[high] = table_entry(fresh)
		}
		next := (slots[high] & pte_address) << 4
		if next < p.board.tables_address || next - p.board.tables_address >= p.dart.used {
			return false
		}
		mut pages := p.table(next)
		if pages[low] & pte_valid != 0 {
			return false
		}
		pages[low] = page_entry(physical)
	}
	return true
}

pub fn (mut p Port) publish() bool {
	if !p.ready {
		return false
	}
	p.stage = .translation
	for function in 0 .. functions {
		if p.function[function].attached && !p.dart_flush(stream_of(function)) {
			return false
		}
	}
	return true
}

// What the DART refused a function, if anything: how, and at which address.
pub struct Fault {
pub:
	refused bool
	status  u32
	address u64
}

pub fn (p &Port) fault(function int) Fault {
	if !p.ready || !p.link_settled() || p.dart.version < 0x0202 || function < 0
		|| function >= functions {
		return Fault{}
	}
	stream := u64(stream_of(function))
	if p.dart_read(dart_exception) & (u32(1) << stream) == 0 {
		return Fault{}
	}
	block := dart_stream_error + 0x40 * stream
	return Fault{
		refused: true
		status:  p.dart_read(block)
		address: u64(p.dart_read(block + 8)) | u64(p.dart_read(block + 12)) << 32
	}
}

pub fn (p &Port) dart_version() u32 {
	return p.dart.version
}

pub fn (p &Port) dart_levels() int {
	return p.dart.levels
}
