// SPDX-License-Identifier: GPL-2.0-only
// Copyright (c) 2026 Alexander Medvednikov
//
// The power chip of an M5 Pro or Max, as far as a restart needs it: three bytes of its
// scratchpad that iBoot looks at. They say how far the system that was running came,
// how often one did not come to its end, and whether the machine is to stay off. Without
// the last a machine that is switched off starts again.
//
// The chip is on an SPMI bus, reached through a queue of commands. What is written to
// the queue is from
//   Linux  drivers/spmi/spmi-apple-controller.c (GPL-2.0), generation 4 of the
//          controller, polled,
//   Linux  drivers/base/regmap/regmap-spmi.c: the commands for a 16-bit address,
//   Linux  drivers/power/reset/macsmc-reboot.c (Dual MIT/GPL): the bytes and when they
//          are written; t6050-die0.dtsi has where they are.
//
// Registers and delays go through the functions given here: tests/apple-pmu is the
// other end of them. One caller at a time.
module pmu

// The registers of the queue.
const queue_status = u64(0x200)
const queue_command = u64(0x210)
const queue_reply = u64(0x220)
const reply_empty = u32(1) << 30

// Extended Register Write Long and Read Long of one byte.
const write_long = u32(0x30)
const read_long = u32(0x38)
const command_sent = u32(1) << 15
// A reply begins with the command and whom it was for.
const reply_acknowledged = u32(1) << 15
const reply_parity = u32(1) << 16

// How long an answer may take, and how often it is looked for.
const answer_us = u32(50000)
const poll_us = u32(10)
// More than the queue of replies holds.
const replies_max = 64

// From the start of the scratchpad.
const boot_stage = u16(0x1)
const error_counts = u16(0x2)
const shutdown_flag = u16(0xf)
const stay_off = u8(1) << 3

// The stages.
const stage_ended = u8(0x00)
const stage_kernel = u8(0x30)

pub struct Pmu {
pub mut:
	context  voidptr
	read32   fn (voidptr, u64) u32  = unsafe { nil }
	write32  fn (voidptr, u64, u32) = unsafe { nil }
	delay_us fn (voidptr, u32)      = unsafe { nil }
	// The registers of the queue, whom the chip is on the bus, and its scratchpad.
	queue   u64
	usid    u8
	scratch u16
	// What went wrong last, with the word that showed it.
	what &char = unsafe { nil }
	word u32
mut:
	// The last exchange did not end: its answer may still come.
	stale bool
}

// What iBoot left.
pub struct Found {
pub mut:
	stage       u8
	boot_errors u8
	panics      u8
}

fn (mut p Pmu) fail(what &char, word u32) bool {
	p.what = what
	p.word = word
	return false
}

fn (p &Pmu) empty() bool {
	return p.read32(p.context, p.queue + queue_status) & reply_empty != 0
}

// After an exchange that failed: the time of a whole one for the bus to finish, then
// what came late is read out, so that it is not taken for the answer to another.
fn (mut p Pmu) recover() bool {
	p.delay_us(p.context, answer_us)
	for _ in 0 .. replies_max {
		if p.empty() {
			p.stale = false
			return true
		}
		p.read32(p.context, p.queue + queue_reply)
	}
	return p.fail(c'the replies do not end', 0)
}

fn (mut p Pmu) await() bool {
	for _ in 0 .. answer_us / poll_us {
		if !p.empty() {
			return true
		}
		p.delay_us(p.context, poll_us)
	}
	return false
}

// One command, with its word of data if it is a write. The word of data of a read.
fn (mut p Pmu) exchange(kind u32, at u16, data u32) (bool, u32) {
	if p.stale && !p.recover() {
		return false, 0
	}
	p.write32(p.context, p.queue + queue_command, kind | u32(p.usid) << 8 | command_sent | u32(at) << 16)
	if kind == write_long {
		p.write32(p.context, p.queue + queue_command, data)
	}
	p.stale = true
	if !p.await() {
		return p.fail(c'no answer', u32(at)), 0
	}
	reply := p.read32(p.context, p.queue + queue_reply)
	if reply & 0xff != kind || (reply >> 8) & 0x7f != u32(p.usid) {
		return p.fail(c'the answer is to something else', reply), 0
	}
	mut value := u32(0)
	if kind == read_long {
		if p.empty() {
			return p.fail(c'the answer has no data', reply), 0
		}
		value = p.read32(p.context, p.queue + queue_reply)
	}
	if !p.empty() {
		return p.fail(c'the answer goes on', reply), 0
	}
	p.stale = false
	if kind == read_long && reply & reply_parity == 0 {
		return p.fail(c'the data is damaged', reply), 0
	}
	if kind == write_long && reply & reply_acknowledged == 0 {
		return p.fail(c'not acknowledged', reply), 0
	}
	return true, value
}

fn (mut p Pmu) read(cell u16) (bool, u8) {
	done, value := p.exchange(read_long, p.scratch + cell, 0)
	return done, u8(value)
}

fn (mut p Pmu) write(cell u16, value u8) bool {
	done, _ := p.exchange(write_long, p.scratch + cell, u32(value))
	return done
}

// A system has started. The counts are shown by the caller, and begin again.
pub fn (mut p Pmu) started(mut found Found) bool {
	mut done, stage := p.read(boot_stage)
	if !done {
		return false
	}
	found.stage = stage
	if !p.write(boot_stage, stage_kernel) {
		return false
	}
	mut counts := u8(0)
	done, counts = p.read(error_counts)
	if !done {
		return false
	}
	found.boot_errors = counts & 0xf
	found.panics = counts >> 4
	return counts == 0 || p.write(error_counts, 0)
}

// It ends in order, and the machine is to stay off or to start again. Both are tried.
pub fn (mut p Pmu) ending(off bool) bool {
	ended := p.write(boot_stage, stage_ended)
	done, flags := p.read(shutdown_flag)
	if !done {
		return false
	}
	wanted := if off { flags | stay_off } else { flags & ~stay_off }
	return p.write(shutdown_flag, wanted) && ended
}
