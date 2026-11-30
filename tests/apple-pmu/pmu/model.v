// SPDX-License-Identifier: GPL-2.0-only
// Copyright (c) 2026 Alexander Medvednikov
//
// The bus and the power chip as Linux's driver knows them: a queue of commands, one of
// replies, and 64 KiB of registers of which nothing but the scratchpad's three bytes may
// be touched. What the references do not do is written down in `violations`.
module pmu

const model_queue = u64(0x28a014000)
const model_usid = u8(0xe)
const model_scratch = u16(0xf800)

@[heap]
struct Model {
mut:
	pmu        Pmu
	cells      map[int]u8
	trace      []string
	violations []string
	// Replies: the words, and when each can be read.
	replies []u32
	due     []u64
	now     u64
	// The write whose word of data is awaited, or -1.
	half int = -1
	// How long the chip takes, and what is wrong with it, for the exchange of this
	// number and, if it is `lasting`, the ones after it.
	latency  u64 = 30
	fault    Fault
	fault_at int = -1
	lasting  bool
	count    int
	ignore   bool // reads of the replies do not empty them
}

enum Fault {
	none
	silent
	late
	other_command
	other_chip
	no_data
	extra
	parity
	refused
	endless
}

fn model_of(context voidptr) &Model {
	return unsafe { &Model(context) }
}

fn model_read32(context voidptr, address u64) u32 {
	mut m := model_of(context)
	match address - model_queue {
		0x200 {
			return if m.replies.len == 0 || m.due[0] > m.now { u32(0x40000000) } else { u32(0x01000000) }
		}
		0x220 {
			if m.replies.len == 0 || m.due[0] > m.now {
				m.violations << 'a reply read that is not there'
				return 0xffffffff
			}
			value := m.replies[0]
			if !m.ignore {
				m.replies.delete(0)
				m.due.delete(0)
			}
			return value
		}
		else {
			m.violations << 'read of ${address:x}'
			return 0
		}
	}
}

fn (mut m Model) reply(word u32, after u64) {
	m.replies << word
	m.due << m.now + after
}

fn (mut m Model) answer(opcode u32, cell int, data u32) {
	fault := if m.count == m.fault_at || (m.lasting && m.fault_at >= 0 && m.count >= m.fault_at) {
		m.fault
	} else {
		Fault.none
	}
	m.count++
	if fault == .silent {
		return
	}
	mut word := opcode | u32(model_usid) << 8
	latency := if fault == .late { u64(60000) } else { m.latency }
	if fault == .other_command {
		word ^= 1
	}
	if fault == .other_chip {
		word ^= 0x100
	}
	if opcode == 0x38 {
		if fault != .parity {
			word |= 0x10000
		}
		m.reply(word, latency)
		if fault != .no_data {
			// Only the lowest byte is the register.
			m.reply(0xa5a5a500 | u32(m.cells[cell] or { u8(0) }), latency)
		}
	} else {
		if fault == .refused {
			m.reply(word, latency)
		} else {
			m.cells[cell] = u8(data)
			m.reply(word | 0x8000, latency)
		}
	}
	if fault == .extra {
		m.reply(0x1234, latency)
	}
	if fault == .endless {
		m.ignore = true
	}
}

fn model_write32(context voidptr, address u64, value u32) {
	mut m := model_of(context)
	if address != model_queue + 0x210 {
		m.violations << 'write of ${value:x} to ${address:x}'
		return
	}
	if m.half >= 0 {
		cell := m.half
		m.half = -1
		if value > 0xff {
			m.violations << 'more than a byte: ${value:x}'
		}
		m.trace << 'write ${cell:x} ${value:x}'
		m.answer(0x30, cell, value)
		return
	}
	if m.replies.len != 0 {
		m.violations << 'a command while an answer is unread'
	}
	opcode := value & 0xff
	cell := int(value >> 16)
	if value & 0xff00 != 0x8e00 {
		m.violations << 'command ${value:x} is not for this chip'
	}
	if cell !in [0xf801, 0xf802, 0xf80f] {
		m.violations << 'register ${cell:x} is not one of the three'
	}
	if opcode == 0x38 {
		m.trace << 'read ${cell:x}'
		m.answer(0x38, cell, 0)
	} else if opcode == 0x30 {
		m.half = cell
	} else {
		m.violations << 'command ${value:x} is none known'
	}
}

fn model_delay_us(context voidptr, us u32) {
	mut m := model_of(context)
	m.now += us
}

fn new_model() &Model {
	mut m := &Model{}
	m.pmu = Pmu{
		context:  m
		read32:   model_read32
		write32:  model_write32
		delay_us: model_delay_us
		queue:    model_queue
		usid:     model_usid
		scratch:  model_scratch
	}
	m.cells[0xf801] = 0x2f
	m.cells[0xf802] = 0
	m.cells[0xf80f] = 0xa4
	return m
}
