// SPDX-License-Identifier: GPL-2.0-only
// Copyright (c) 2026 Alexander Medvednikov
//
// dart-mtp and its address filter, from apple-dart.c, io-pgtable-dart.c and m1n1's dapf.c:
// what may be written to them and when, and a walk of the tables of its own. It walks what
// the tables held when the stream was flushed last, with a barrier before that.
module machine

pub struct Dart {
pub mut:
	version      u32 = 0x0204
	streams      u32 = 16
	address_bits u32 = 42
	memory_bits  u32 = 42
	page_bits    u32 = 14
	locked       bool
	// Of the filter, the registers of one entry.
	filter_locked   bool
	filter_deaf     bool
	control         [256]u32
	root            [256]u32
	enabled         [8]u32
	exceptions      [8]u32
	diagnose        u32
	fault           u32
	fault_address   u64
	error           u32
	busy_until      u64
	stuck           bool
	ignores_root    bool
	ignores_control bool
	settled         bool
	// Where the reset stands.
	closed   u32
	cleared  u32
	flushed  [256]int
	unmasked bool
	unlocked int
	attached bool
	// The filter's entries, and how many have been written.
	start          [16]u64
	end            [16]u64
	access         [16]u32
	kind           [16]u32
	filter_control [16]u32
	filter_written int
	filter_step    int
}

fn (mut d Dart) init() {
	// As iBoot may leave it: streams in use, with tables that are gone by now.
	for i in 0 .. 16 {
		d.control[i] = 6
		d.root[i] = 0x1234_5679
	}
	d.enabled[0] = 0x0000_0001
}

fn (mut m Machine) dart_read(offset u64) u32 {
	d := unsafe { &m.dart }
	if offset >= 0x1000 && offset < 0x1000 + 4 * u64(d.streams) {
		return d.control[int((offset - 0x1000) / 4)]
	}
	if offset >= 0x1400 && offset < 0x1400 + 4 * u64(d.streams) {
		return d.root[int((offset - 0x1400) / 4)]
	}
	if offset >= 0x4000 && offset < 0x4000 + 4 * u64((d.streams + 31) / 32) && d.version >= 0x0202 {
		return d.exceptions[int((offset - 0x4000) / 4)]
	}
	return match offset {
		0x00 { u32(d.page_bits << 24) | 0x20 }
		0x04 { u32(1) }
		0x08 { u32(d.memory_bits << 24) | u32(d.address_bits << 16) | d.version }
		0x0c { u32(0x20000) | d.streams }
		0x80 {
			if d.stuck || m.ns < d.busy_until { u32(1) << 31 } else { u32(0) }
		}
		0x100 { d.error }
		0x200 {
			if d.locked { u32(1) } else { u32(0) }
		}
		0x208 {
			if d.filter_locked { u32(4) } else { u32(0) }
		}
		0x210 { d.diagnose }
		0x704 { u32(0) }
		// Of stream 0: how it was refused something, and at which address.
		0x8000 { d.fault }
		0x8008 { u32(d.fault_address) }
		0x800c { u32(d.fault_address >> 32) }
		else {
			m.complain('read of the DART at ${offset:x}')
			u32(0)
		}
	}
}

fn (mut m Machine) dart_write(offset u64, value u32) {
	mut d := unsafe { &m.dart }
	if d.locked {
		m.complain('the locked DART is written ${value:x} at ${offset:x}')
		return
	}
	// Until every stream is closed nothing else happens, and nothing at all once the MTP
	// uses it.
	if m.mtp.runs != 0 {
		m.complain('the DART is written ${value:x} at ${offset:x} with the CPU running')
	}
	if offset >= 0x1000 && offset < 0x1000 + 4 * u64(d.streams) {
		m.dart_control(u32((offset - 0x1000) / 4), value)
		return
	}
	if offset >= 0x1400 && offset < 0x1400 + 4 * u64(d.streams) {
		m.dart_root(u32((offset - 0x1400) / 4), value)
		return
	}
	if offset >= 0xc00 && offset < 0xc00 + 4 * u64((d.streams + 31) / 32) {
		if value != 0xffffffff || d.cleared != d.streams {
			m.complain('streams are enabled with ${value:x}')
		}
		d.enabled[int((offset - 0xc00) / 4)] = value
		return
	}
	if offset >= 0x4000 && offset < 0x4000 + 4 * u64((d.streams + 31) / 32) && d.version >= 0x0202 {
		word := int((offset - 0x4000) / 4)
		if value != d.exceptions[word] || value == 0 || d.enabled[0] != 0xffffffff {
			m.complain('exceptions are acknowledged with ${value:x}')
		}
		d.exceptions[word] = 0
		d.settled = false
		return
	}
	match offset {
		0x80 { m.dart_command(value) }
		0x100 {
			if d.version >= 0x0202 || value != d.error {
				m.complain('the error is acknowledged with ${value:x}')
			}
			d.error = 0
		}
		0x104 {
			if value != 0 || d.enabled[0] != 0xffffffff {
				m.complain('the errors are masked with ${value:x}')
			}
			d.unmasked = true
		}
		else { m.complain('the DART is written ${value:x} at ${offset:x}') }
	}
}

fn (mut m Machine) dart_control(stream u32, value u32) {
	mut d := unsafe { &m.dart }
	if d.closed < d.streams {
		if value != 0 || stream != d.closed {
			m.complain('stream ${stream} is closed with ${value:x}')
		}
		d.closed++
		d.control[stream] = value
		return
	}
	want := u32(1) | if d.address_bits > 36 { u32(8) } else { u32(0) }
	if stream != 0 || value != want || d.root[0] & 1 == 0 {
		m.complain('stream ${stream} is set to ${value:x}')
	}
	if !d.ignores_control {
		d.control[stream] = value
	}
	d.attached = false
}

fn (mut m Machine) dart_root(stream u32, value u32) {
	mut d := unsafe { &m.dart }
	if d.cleared < d.streams {
		if value != 0 || stream != d.cleared || d.closed != d.streams {
			m.complain('the root of stream ${stream} is cleared with ${value:x}')
		}
		d.cleared++
		d.root[stream] = value
		return
	}
	address := u64(value >> 2) << 14
	mut flushed := true
	for i in 0 .. int(d.streams) {
		if d.flushed[i] == 0 {
			flushed = false
		}
	}
	if stream != 0 || value & 3 != 1 || address < tables_at || address >= tables_at + tables_length
		|| !flushed || !d.unmasked || !d.settled {
		m.complain('the root of stream ${stream} is ${value:x}')
	}
	if !d.ignores_root {
		d.root[stream] = value
	}
}

fn (mut m Machine) dart_command(value u32) {
	mut d := unsafe { &m.dart }
	if m.ns < d.busy_until || d.stuck {
		m.complain('a command while the DART is busy')
	}
	if !d.settled {
		m.complain('a command without a barrier')
	}
	d.settled = false
	d.busy_until = m.ns + 5000
	if value == 0x400 {
		if d.diagnose & 2 == 0 || d.version < 0x0202 {
			m.complain('the DART is unlocked for no reason')
		}
		d.unlocked++
		return
	}
	stream := value & 0xff
	want := u32(0x100) | stream | if d.version >= 0x0202 { u32(0x8000) } else { u32(0) }
	if value != want || stream >= d.streams {
		m.complain('the DART is given the command ${value:x}')
		return
	}
	if d.exceptions[0] != 0 && d.version >= 0x0202 {
		m.complain('a flush with exceptions pending')
	}
	if d.diagnose & 2 != 0 && d.unlocked == 0 && d.version >= 0x0202 {
		m.complain('a flush of a DART that has locked up')
	}
	d.flushed[stream]++
	if stream == 0 {
		C.memcpy(m.snapshot, m.tables, uint(tables_length))
		d.attached = d.root[0] & 1 != 0 && d.control[0] & 1 != 0
	}
}

// What an address of the MTP's is in memory, or ~0.
pub fn (mut m Machine) translate(stream u32, address u64) u64 {
	d := unsafe { &m.dart }
	nothing := ~u64(0)
	if d.enabled[stream / 32] & (u32(1) << (stream % 32)) == 0 {
		return nothing
	}
	control := d.control[stream]
	if control & 1 == 0 || control & 0x86 != 0 || d.root[stream] & 1 == 0 {
		return nothing
	}
	seen := address & ((u64(1) << d.address_bits) - 1)
	mut table := u64(d.root[stream] >> 2) << 14
	mut shift := if control & 8 != 0 { 36 } else { 25 }
	for {
		if table < tables_at || table + 0x4000 > tables_at + tables_length {
			m.complain('a table at ${table:x}')
			return nothing
		}
		entry := word64(m.snapshot, table - tables_at + ((seen >> shift) & 0x7ff) * 8)
		if entry & 1 == 0 {
			return nothing
		}
		next := (entry & 0x3f_ffff_fc00) << 4
		if shift == 14 {
			// The whole page: it begins at 0 and ends at 0xfff, in both cases inclusive.
			if entry >> 52 != 0 || (entry >> 40) & 0xfff != 0xfff || entry & 0xe != 0 {
				m.complain('a page entry ${entry:x}')
			}
			return next | (seen & 0x3fff)
		}
		if entry & ~u64(0x3f_ffff_fc01) != 0 {
			m.complain('a table entry ${entry:x}')
		}
		table = next
		shift -= 11
	}
	return nothing
}

// How much of the window is something to the MTP, in pages.
pub fn (mut m Machine) reachable() int {
	mut pages := 0
	for at := window_at - 0x4000; at < window_at + 0x4000000; at += 0x4000 {
		if m.translate(0, at) != ~u64(0) {
			pages++
		}
	}
	return pages
}

// The list of the tree: where the MTP's pins and buses are (dapf-instance-0).
fn filter_list() []u8 {
	mut list := []u8{}
	for pair in [[u64(0x28830c000), 0x28830c07f], [u64(0x288320900), 0x288320b1b],
		[u64(0x2881e4050), 0x2881e4053], [u64(0x288360100), 0x28836010b],
		[u64(0x288f00014), 0x288f00017], [u64(0x288380020), 0x288380023],
		[u64(0x288200324), 0x288200327], [u64(0x2881e4064), 0x2881e4067],
		[u64(0x2881e4068), 0x2881e406b]] {
		mut record := []u8{len: 52}
		for i in 0 .. 8 {
			record[i] = u8(pair[0] >> (8 * i))
			record[8 + i] = u8(pair[1] >> (8 * i))
		}
		record[16] = 1
		record[49] = 3
		record[50] = 1
		list << record
	}
	return list
}

fn (mut m Machine) filter_slot(offset u64, what u64) int {
	slot := int(offset / 0x40)
	if offset % 0x40 != what || slot >= m.list.len / 52 {
		return -1
	}
	return slot
}

// Five registers to an entry, in m1n1's order, entry after entry.
fn (mut m Machine) filter_next(offset u64, what u64, step int) int {
	mut d := unsafe { &m.dart }
	slot := m.filter_slot(offset, what)
	if d.filter_locked || slot != d.filter_written || step != d.filter_step || m.mtp.runs != 0 {
		m.complain('the filter is written at ${offset:x}')
		return -1
	}
	d.filter_step++
	if d.filter_step == 5 {
		d.filter_step = 0
		d.filter_written++
	}
	return slot
}

fn (mut m Machine) filter_write32(offset u64, value u32) {
	mut d := unsafe { &m.dart }
	within := offset % 0x40
	match within {
		0x04 {
			slot := m.filter_next(offset, 0x04, 0)
			if slot >= 0 {
				d.access[slot] = value
				if value != word32(m.list.data, u64(slot * 52 + 24)) {
					m.complain('access ${value:x} of entry ${slot}')
				}
			}
		}
		0x00 {
			slot := m.filter_next(offset, 0x00, 3)
			if slot >= 0 {
				d.filter_control[slot] = value
				if value != u32(m.list[slot * 52 + 49]) * 16 + u32(m.list[slot * 52 + 50]) {
					m.complain('control ${value:x} of entry ${slot}')
				}
			}
		}
		0x20 {
			slot := m.filter_next(offset, 0x20, 4)
			if slot >= 0 {
				d.kind[slot] = value
				if value != word32(m.list.data, u64(slot * 52 + 16)) {
					m.complain('kind ${value:x} of entry ${slot}')
				}
			}
		}
		else { m.complain('the filter is written ${value:x} at ${offset:x}') }
	}
}

fn (mut m Machine) filter_write64(offset u64, value u64) {
	mut d := unsafe { &m.dart }
	step := if offset % 0x40 == 8 { 1 } else { 2 }
	slot := m.filter_next(offset, if step == 1 { u64(8) } else { u64(0x10) }, step)
	if slot < 0 {
		return
	}
	if value != word64(m.list.data, u64(slot * 52 + (step - 1) * 8)) {
		m.complain('range ${value:x} of entry ${slot}')
	}
	if d.filter_deaf {
		return
	}
	if step == 1 {
		d.start[slot] = value
	} else {
		d.end[slot] = value
	}
}

fn (mut m Machine) filter_read32(offset u64) u32 {
	m.complain('read32 of the filter at ${offset:x}')
	return 0
}

// The low two bits of an end do not read back.
fn (mut m Machine) filter_read64(offset u64) u64 {
	slot := int(offset / 0x40)
	if slot < 16 && offset % 0x40 == 8 {
		return m.dart.start[slot]
	}
	if slot < 16 && offset % 0x40 == 0x10 {
		return m.dart.end[slot] & ~u64(3)
	}
	m.complain('read64 of the filter at ${offset:x}')
	return 0
}
