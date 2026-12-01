// SPDX-License-Identifier: GPL-2.0-only
// Copyright (c) 2026 Alexander Medvednikov
//
// A model of the MTP of an M5 Max MacBook Pro (J716c) and of what is between it and the
// CPU: its control block and mailbox, the DART with the address filter, the FIFO, the
// firmware's RTKit session and its HID transport. It is written from the references named
// in kernel/apple/mtp/mtpcore/core.v, seen from the other side, and shares nothing with
// the kernel's files: offsets, bits and messages are written down here a second time.
//
// Whatever is done to it that the references do not do is a complaint (fails): a register
// they do not touch, another width, a value they do not write, an order they do not keep,
// a message or a frame they do not send, waiting where nothing may wait. Time passes only
// with delays and with each access.
//
// What repeats allocates nothing, so that allocation_test.v counts the driver's alone.
module machine

#include <stdlib.h>
#include <string.h>

fn C.posix_memalign(memory &voidptr, alignment uint, size uint) i32
fn C.memset(voidptr, i32, uint) voidptr
fn C.memcpy(voidptr, voidptr, uint) voidptr

// Where everything is on a J716c: IODeviceMemory in its tree, and t6050-max.dtsi.
pub const asc_at = u64(0x294600000)
pub const mailbox_at = u64(0x294608000)
pub const dart_at = u64(0x294800000)
pub const dart_length = u64(0xc000)
pub const filter_at = u64(0x294810000)
pub const filter_span = u64(0x4000)
pub const irq_at = u64(0x294b14000)
pub const data_at = u64(0x294b34000)
pub const sram_at = u64(0x294c00000)
pub const sram_length = u64(0xc4000)
pub const window_at = u64(0x10000004000)
pub const window_length = u64(0xffff0000)
// Where the memory for the DART and for the MTP is, to them.
pub const tables_at = u64(0x10040000000)
pub const memory_at = u64(0x10050000000)
pub const tables_length = u64(0x10000)

pub enum Where {
	asc
	mailbox
	dart
	filter
	irq
	fifo
}

pub struct Write {
pub:
	place  Where
	offset u64
	width  int
	value  u64
}

@[heap]
pub struct Machine {
pub mut:
	// Nanoseconds.
	ns    u64 = 7_000_000_000
	fails []string
	// Every register write, until somebody turns that off.
	trace   []Write
	tracing bool = true
	// Inside of poll(): nothing may wait, and what it does is counted.
	polling       bool
	accesses      int
	most          int
	barriers      u64
	slept         u64
	tables        &u8 = unsafe { nil }
	memory        &u8 = unsafe { nil }
	snapshot      &u8 = unsafe { nil }
	memory_length u64
	sram          []u32
	// The list for the filter, as the tree has it.
	list []u8

	// The CPU, its mailbox and RTKit.
	mtp Mtp
	// The DART and its filter.
	dart Dart
	// The FIFO.
	fifo Fifo
	// And what is on the other side of it.
	hid  Hid
	todo [128]Todo
	// Only registers are judged, and what is written to them, not what is said over them.
	lenient bool
	// Something has happened that the reference firmware does not survive.
	upset string
}

pub fn new() &Machine {
	mut m := &Machine{}
	m.memory_length = 0x200000
	mut p := unsafe { nil }
	C.posix_memalign(&p, 0x4000, uint(tables_length))
	m.tables = p
	C.posix_memalign(&p, 0x4000, uint(m.memory_length))
	m.memory = p
	C.posix_memalign(&p, 0x4000, uint(tables_length))
	m.snapshot = p
	// Whatever was in memory before is not the driver's to count on.
	C.memset(m.tables, 0xa5, uint(tables_length))
	C.memset(m.memory, 0x5a, uint(m.memory_length))
	C.memset(m.snapshot, 0, uint(tables_length))
	m.sram = []u32{len: int(sram_length / 4)}
	m.list = filter_list()
	m.trace = []Write{cap: 4096}
	m.mtp.init()
	m.dart.init()
	m.fifo.init()
	m.hid.init()
	return m
}

pub fn (m &Machine) us() u64 {
	return m.ns / 1000
}

pub fn (mut m Machine) complain(what string) {
	if m.fails.len < 40 {
		m.fails << '${m.us()}: ${what}'
	}
}

// About what was said, and not how.
fn (mut m Machine) protest(what string) {
	if !m.lenient {
		m.complain(what)
	}
}

// The time a test lets pass by itself.
pub fn (mut m Machine) pass(us u64) {
	end := m.ns + us * 1000
	for m.ns < end {
		next := m.next_due(end)
		m.ns = if next > m.ns { next } else { m.ns + 1 }
		m.run()
	}
}

pub enum What {
	nothing
	send // a message: a, on endpoint b
	boot // the firmware begins
	greet
	map
	buffers
	power
	talk     // the HID transport begins
	announce // interface a, packet b
	ready    // interface a
	acknowledge
	report // the bytes are in the outbox already
}

struct Todo {
mut:
	at   u64
	what What
	a    u64
	b    u64
	c    u64
}

pub fn (mut m Machine) later(us u64, what What, a u64, b u64, c u64) {
	for i in 0 .. 128 {
		if m.todo[i].what == .nothing {
			m.todo[i].at = m.ns + us * 1000
			m.todo[i].what = what
			m.todo[i].a = a
			m.todo[i].b = b
			m.todo[i].c = c
			return
		}
	}
	panic('too much to do')
}

fn (m &Machine) next_due(end u64) u64 {
	mut next := end
	if m.fifo.arrived < m.fifo.count && m.fifo.piece_due * 1000 < next {
		next = m.fifo.piece_due * 1000
	}
	for i in 0 .. 128 {
		if m.todo[i].what != .nothing && m.todo[i].at < next {
			next = m.todo[i].at
		}
	}
	return next
}

// Everything that is due, the oldest first.
pub fn (mut m Machine) run() {
	for _ in 0 .. 1000 {
		mut oldest := -1
		for i in 0 .. 128 {
			if m.todo[i].what != .nothing && m.todo[i].at <= m.ns
				&& (oldest < 0 || m.todo[i].at < m.todo[oldest].at) {
				oldest = i
			}
		}
		if oldest < 0 {
			break
		}
		what := m.todo[oldest].what
		a := m.todo[oldest].a
		b := m.todo[oldest].b
		c := m.todo[oldest].c
		m.todo[oldest].what = .nothing
		m.perform(what, a, b, c)
	}
	m.mtp_run()
	m.fifo_run()
}

fn (mut m Machine) perform(what What, a u64, b u64, c u64) {
	match what {
		.nothing {}
		.send { m.mtp_send(a, u32(b)) }
		.boot { m.mtp_boot() }
		.greet { m.mtp_greet() }
		.map { m.mtp_map(int(a)) }
		.buffers { m.mtp_buffers() }
		.power { m.mtp_power() }
		.talk { m.hid_talk() }
		.announce { m.hid_announce(int(a), int(b)) }
		.ready { m.hid_ready(int(a)) }
		.acknowledge { m.hid_acknowledge(int(a), u32(b), c) }
		.report {}
	}
}

fn (mut m Machine) access(address u64, length u64) (Where, u64, bool) {
	m.ns += 100
	if m.polling {
		m.accesses++
		if m.accesses > m.most {
			m.most = m.accesses
		}
	}
	m.run()
	if m.upset.len == 0 && m.fifo.partial() && !m.fifo.writing(address) {
		m.upset = 'a frame is interrupted by an access to ${address:x}'
		m.complain(m.upset)
	}
	if address & (length - 1) == 0 {
		if address >= asc_at && address < asc_at + 0x50 {
			return Where.asc, address - asc_at, true
		}
		if address >= mailbox_at && address < mailbox_at + 0x840 {
			return Where.mailbox, address - mailbox_at, true
		}
		if address >= dart_at && address < dart_at + dart_length {
			return Where.dart, address - dart_at, true
		}
		if address >= filter_at && address < filter_at + filter_span {
			return Where.filter, address - filter_at, true
		}
		if address >= irq_at && address < irq_at + 8 {
			return Where.irq, address - irq_at, true
		}
		if address >= data_at && address < data_at + 0x30 {
			return Where.fifo, address - data_at, true
		}
	}
	return Where.asc, 0, false
}

fn model(context voidptr) &Machine {
	return unsafe { &Machine(context) }
}

pub fn read32(context voidptr, address u64) u32 {
	mut m := model(context)
	if address >= sram_at && address < sram_at + sram_length && address & 3 == 0 {
		m.ns += 100
		return m.sram[int((address - sram_at) / 4)]
	}
	place, offset, known := m.access(address, 4)
	if !known {
		m.complain('read32 of ${address:x}')
		return 0xffffffff
	}
	return match place {
		.asc { m.asc_read(offset) }
		.mailbox { m.mailbox_read32(offset) }
		.dart { m.dart_read(offset) }
		.filter { m.filter_read32(offset) }
		.fifo { m.fifo_read(offset) }
		.irq {
			m.complain('read of the FIFO interrupts')
			u32(0)
		}
	}
}

pub fn read64(context voidptr, address u64) u64 {
	mut m := model(context)
	place, offset, known := m.access(address, 8)
	if known && place == .mailbox {
		return m.mailbox_read64(offset)
	}
	if known && place == .filter {
		return m.filter_read64(offset)
	}
	m.complain('read64 of ${address:x}')
	return ~u64(0)
}

pub fn write32(context voidptr, address u64, value u32) {
	mut m := model(context)
	place, offset, known := m.access(address, 4)
	if !known {
		m.complain('write32 of ${value:x} to ${address:x}')
		return
	}
	if m.tracing {
		m.trace << Write{place, offset, 4, u64(value)}
	}
	match place {
		.asc { m.asc_write(offset, value) }
		.mailbox { m.complain('write32 to the mailbox at ${offset:x}') }
		.dart { m.dart_write(offset, value) }
		.filter { m.filter_write32(offset, value) }
		.fifo { m.fifo_write(offset, value) }
		.irq {
			if (offset == 0 && value != 0) || (offset == 4 && value != 0xffffffff) {
				m.complain('the FIFO interrupts are written ${value:x} at ${offset:x}')
			}
			if offset == 0 {
				m.fifo.masked = true
			} else {
				m.fifo.acknowledged = m.fifo.masked
			}
		}
	}
}

pub fn write64(context voidptr, address u64, value u64) {
	mut m := model(context)
	place, offset, known := m.access(address, 8)
	if known && m.tracing {
		m.trace << Write{place, offset, 8, value}
	}
	if known && place == .mailbox {
		m.mailbox_write(offset, value)
		return
	}
	if known && place == .filter {
		m.filter_write64(offset, value)
		return
	}
	m.complain('write64 of ${value:x} to ${address:x}')
}

pub fn now_us(context voidptr) u64 {
	mut m := model(context)
	m.ns += 50
	m.run()
	return m.us()
}

fn (mut m Machine) waits(us u64) {
	if m.polling {
		m.complain('poll() waits')
	}
	if m.fifo.partial() {
		m.complain('a frame is interrupted by a delay')
	}
	m.slept += us
	m.pass(us)
}

pub fn delay_us(context voidptr, us u32) {
	mut m := model(context)
	if us > 1000 {
		m.complain('the CPU is kept for ${us} us')
	}
	m.waits(u64(us))
}

pub fn sleep_ms(context voidptr, ms u32) {
	mut m := model(context)
	m.waits(u64(ms) * 1000)
}

pub fn barrier(context voidptr) {
	mut m := model(context)
	m.barriers++
	m.mtp.read_settled = true
	m.mtp.write_settled = true
	m.dart.settled = true
}

pub fn put16(mut into []u8, at int, value u32) {
	into[at] = u8(value)
	into[at + 1] = u8(value >> 8)
}

pub fn word32(data &u8, at u64) u32 {
	return unsafe { u32(data[at]) | u32(data[at + 1]) << 8 | u32(data[at + 2]) << 16 | u32(data[at + 3]) << 24 }
}

pub fn word64(data &u8, at u64) u64 {
	return u64(word32(data, at)) | u64(word32(data, at + 4)) << 32
}
