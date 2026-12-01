// SPDX-License-Identifier: GPL-2.0-only
// Copyright (c) 2026 Alexander Medvednikov
//
// The HID transport over the FIFO, from Linux's dockchannel-hid.c (GPL-2.0 OR MIT). The
// MTP is one device with a number of interfaces, which it announces by name on the one
// that is always there, "comm": the keyboard, the trackpad, "stm", which knows what
// machine this is, and more. Each is asked for by number, and then reports. A command is
// acknowledged, and an interface has one at a time.
//
// The order is Linux's: STM is enabled as soon as it is announced, and asked for its ID
// once it says that it is ready, and only then the keyboard is. (Its serial number, which
// Linux asks for as well, is nobody's business here.) Linux never enables the others when
// STM does not get that far. Here the keyboard is, after the time Linux gives an
// interface to get ready.
//
// The other interfaces are known by their names and left alone. The trackpad is among
// them: it needs its firmware and the power sequence that goes with it.
module mtpcore

import apple.spi_keyboard.spicore

const interfaces = u32(16)
const interface_comm = u32(0)

const channel_command = u8(0x11)
const channel_report = u8(0x12)

// What a frame's body begins with: flags, a byte, the length of the rest, and a code.
const subheader_bytes = u32(8)
const flags_input = u32(0)
const flags_set_feature = u8(0x80)
const flags_get_feature = u8(0x81)

const event_pin = u8(0xa0)
const event_announce = u8(0xf0)
const event_ready = u8(0xf1)
const announce_bytes = u32(22)
const name_bytes = u32(16)

const block_descriptor = u32(0)
const block_pin = u32(1)
const block_end = u32(2)
const pin_block_bytes = u32(36)

const command_enable = u8(0xb4)
const command_pin_answer = u8(0xa1)
const pin_bytes = u32(5)
const pin_answer_bytes = u32(5)
// "A random Apple-style error code": what Linux answers with when it has no such pin.
const pin_unknown = u32(0xe000f00d)
// Pins asked for that are not answered yet, and how much is kept of each.
const pins = 8
const pin_limit = u32(64)

const stm_report_id = u8(0x10)
const stm_id_bytes = u32(11)

pub const report_keys = u8(1)
pub const report_bytes = u32(10)
// More than the decoder makes of any one report.
const report_room = u32(192)

const command_us = 1000000
const ready_us = 2000000
const silence_us = 5000000

pub enum Kind {
	none
	comm
	keyboard
	stm
	multi_touch
}

enum Purpose {
	nothing
	enable_stm
	enable_keyboard
	ask_id
	answer_pin
}

enum Outcome {
	done
	refused
	unanswered
	unsent
}

struct Interface {
mut:
	kind Kind
	// All of its announcement has come, and how much HID descriptor was in it.
	announced  bool
	descriptor u32
	// It asked for a pin, which it can only get an error for.
	pin   bool
	ready bool
	// What it has been told to do.
	asked      bool
	enabled    bool
	enabled_at u64
	// The command on its way: what it is, and what its acknowledgement has to say.
	sequence u8
	busy     bool
	sent     bool
	sent_at  u64
	flags    u8
	first    u8
	purpose  Purpose
}

struct Pin {
mut:
	length u32
	data   [64]u8
}

struct Transport {
mut:
	since u64
	// The IDs are known, or never will be.
	id_ready  bool
	id_asked  bool
	stm_since u64
	// Reported already.
	told_not_ready bool
	told_silence   bool
	told_typed     bool
	told_pins      u32
	// Requests for pins, oldest at pin_first.
	pin       [8]Pin
	pin_first u32
	pin_count u32
}

// The body of a frame as a whole, after its checksum. Returns the bytes typed.
fn (mut c Core) dispatch(p &u8, length u32, out &u8, capacity u32, mode i32, now u64) u32 {
	index := u32(unsafe { p[5] })
	if index >= interfaces || length < subheader_bytes || c.faces[index].kind == .none {
		return 0
	}
	body := unsafe { p + header_bytes }
	size := le16(unsafe { body + 2 })
	if size + subheader_bytes > length {
		return 0
	}
	data := unsafe { body + subheader_bytes }
	if unsafe { p[1] } == channel_command {
		c.acknowledge(index, unsafe { p[4] }, body, data, size, now)
		return 0
	}
	// Anything else is taken for a report, as Linux does.
	if u32(unsafe { body[0] }) >> 6 != flags_input {
		return 0
	}
	if index == interface_comm {
		c.event(data, size, now)
		return 0
	}
	if c.faces[index].kind == .keyboard {
		return c.keys(index, data, size, out, capacity, mode, now)
	}
	return 0
}

fn (c &Core) is_report(p &u8) bool {
	index := u32(unsafe { p[5] })
	return unsafe { p[1] } != channel_command && index < interfaces
		&& c.faces[index].kind == .keyboard
}

// An event of the MTP's on the comm interface.
fn (mut c Core) event(data &u8, size u32, now u64) {
	if size == 0 {
		return
	}
	match unsafe { data[0] } {
		event_announce { c.announcement(data, size, now) }
		event_ready { c.readiness(data, size) }
		event_pin { c.pin_request(data, size) }
		else {}
	}
}

fn same_name(p &u8, name string) bool {
	for i in 0 .. name.len {
		if unsafe { p[i] } != name[i] {
			return false
		}
	}
	return unsafe { p[name.len] } == 0
}

// The number that a kind of interface was announced with, or `interfaces`.
fn (c &Core) number(kind Kind) u32 {
	for i in u32(1) .. interfaces {
		if c.faces[i].kind == kind {
			return i
		}
	}
	return interfaces
}

fn (mut c Core) announcement(data &u8, size u32, now u64) {
	if size < announce_bytes {
		return
	}
	index := u32(unsafe { data[3] })
	if index == interface_comm || index >= interfaces {
		return
	}
	if c.faces[index].kind == .none {
		name := unsafe { data + 4 }
		kind := if same_name(name, 'keyboard') {
			Kind.keyboard
		} else if same_name(name, 'stm') {
			Kind.stm
		} else if same_name(name, 'multi-touch') {
			Kind.multi_touch
		} else {
			Kind.none
		}
		// Others are none of ours, and neither is a second one of these, or an STM that the
		// tree does not know of.
		if kind == .none || c.number(kind) != interfaces || (kind == .stm && !c.board.has_stm) {
			return
		}
		c.faces[index].kind = kind
	}
	mut it := unsafe { &c.faces[index] }
	mut at := announce_bytes
	for size - at >= 4 {
		kind := le16(unsafe { data + at })
		length := le16(unsafe { data + at + 2 })
		at += 4
		if length > size - at {
			break
		}
		if kind == block_descriptor {
			it.descriptor = length
		} else if kind == block_pin && length >= pin_block_bytes {
			it.pin = true
		} else if kind == block_end {
			break
		}
		at += length
	}
	// More of it is to come.
	if unsafe { data[20] } != 0 || it.announced {
		return
	}
	it.announced = true
	if it.kind == .stm || it.kind == .keyboard {
		c.transport.stm_since = now
	}
	c.note(.announced, u64(index), u64(int(it.kind)), u64(it.descriptor))
}

fn (mut c Core) readiness(data &u8, size u32) {
	if size < 2 {
		return
	}
	index := u32(unsafe { data[1] })
	if index == interface_comm || index >= interfaces || c.faces[index].kind == .none
		|| c.faces[index].ready {
		return
	}
	c.faces[index].ready = true
	if c.faces[index].kind == .keyboard {
		c.note(.ready, u64(index), 0, 0)
	}
}

// The MTP wants a pin moved, which would be the reset of STM or the trackpad. There is
// none here, and it is told so: it waits for an answer.
fn (mut c Core) pin_request(data &u8, size u32) {
	mut t := unsafe { &c.transport }
	if size < pin_bytes {
		return
	}
	if t.told_pins < told_at_most {
		t.told_pins++
		c.note(.pin, u64(unsafe { data[1] }), u64(unsafe { data[2] }), u64(unsafe { data[4] }))
	}
	if size > pin_limit || t.pin_count >= u32(pins) {
		return
	}
	mut slot := unsafe { &t.pin[(t.pin_first + t.pin_count) % u32(pins)] }
	slot.length = size
	for i in u32(0) .. size {
		unsafe {
			slot.data[i] = data[i]
		}
	}
	t.pin_count++
}

// Send a command that has been written to the frame, from its 17th byte on.
fn (mut c Core) command(index u32, flags u8, size u32, purpose Purpose, now u64) {
	mut it := unsafe { &c.faces[index] }
	it.busy = true
	it.sent = false
	it.flags = flags
	it.first = c.fifo.frame[16]
	it.purpose = purpose
	c.compose(index, flags, size, now)
	c.send_frame(now)
}

// The acknowledgement of a command, if it is that: anything that differs is ignored.
fn (mut c Core) acknowledge(index u32, sequence u8, body &u8, data &u8, size u32, now u64) {
	it := unsafe { &c.faces[index] }
	if !it.busy || !it.sent || unsafe { body[0] } != it.flags || size < 1
		|| sequence != it.sequence || unsafe { data[0] } != it.first {
		return
	}
	code := le32(unsafe { body + 4 })
	if it.purpose == .ask_id && code == 0 {
		if size < 1 + stm_id_bytes {
			c.note(.no_stm, 4, u64(size), 0)
		} else {
			id := unsafe { data + 1 }
			c.note(.stm, u64(le16(unsafe { id + 1 })), u64(le16(unsafe { id + 3 })), u64(le16(unsafe { id + 5 })))
		}
	}
	c.finish(index, if code == 0 { Outcome.done } else { Outcome.refused }, code, now)
}

// A command has come to its end, one way or the other.
fn (mut c Core) finish(index u32, outcome Outcome, code u32, now u64) {
	mut it := unsafe { &c.faces[index] }
	purpose := it.purpose
	it.busy = false
	it.sent = false
	it.purpose = .nothing
	it.sequence++
	failed := if outcome == .refused { u64(1) } else { u64(2) }
	match purpose {
		.enable_stm {
			if outcome == .done {
				stm := c.number(.stm)
				c.faces[stm].enabled = true
				c.transport.stm_since = now
			} else {
				c.transport.id_ready = true
				c.note(.no_stm, failed, u64(code), 0)
			}
		}
		.ask_id {
			if outcome != .done {
				c.note(.no_stm, failed, u64(code), 0)
			}
			c.transport.id_ready = true
		}
		.enable_keyboard {
			keyboard := c.number(.keyboard)
			if outcome == .done {
				c.stage = .running
				c.faces[keyboard].enabled = true
				c.faces[keyboard].enabled_at = now
				c.note(.enabled, u64(keyboard), 0, 0)
			} else {
				c.problem(if outcome == .refused {
					'enabling it is refused'
				} else if outcome == .unsent {
					'the FIFO takes no frame'
				} else {
					'enabling it is not answered'
				}, 0, u64(code))
			}
		}
		else {}
	}
}

// What is due: commands that nobody answers, and the next ones.
fn (mut c Core) advance(now u64) {
	mut t := unsafe { &c.transport }
	c.send_frame(now)
	for i in u32(0) .. interfaces {
		if c.faces[i].busy && c.faces[i].sent && now - c.faces[i].sent_at >= command_us {
			c.finish(i, .unanswered, 0, now)
		}
	}
	stm := c.number(.stm)
	keyboard := c.number(.keyboard)
	if stm < interfaces && c.faces[stm].ready && !t.id_asked && c.idle(stm) {
		t.id_asked = true
		c.fifo.frame[16] = stm_report_id
		c.command(stm, flags_get_feature, 1, .ask_id, now)
	}
	if !t.id_ready && keyboard < interfaces && c.faces[keyboard].announced
		&& (stm >= interfaces || !c.faces[stm].ready) && now - t.stm_since >= ready_us {
		t.id_ready = true
		c.note(.no_stm, 3, 0, 0)
	}
	if c.idle(interface_comm) {
		if t.pin_count != 0 {
			c.answer_pin(now)
		} else if stm < interfaces && c.faces[stm].announced && !c.faces[stm].asked {
			c.enable(stm, .enable_stm, now)
		} else if t.id_ready && keyboard < interfaces && c.faces[keyboard].announced
			&& !c.faces[keyboard].asked {
			c.stage = .keyboard
			c.enable(keyboard, .enable_keyboard, now)
		}
	}
	c.look_at_keyboard(keyboard, now)
}

// An interface can be sent a command, and nothing else is on its way out.
fn (c &Core) idle(index u32) bool {
	return !c.faces[index].busy && c.fifo.frame_length == 0
}

fn (mut c Core) enable(index u32, purpose Purpose, now u64) {
	c.faces[index].asked = true
	c.fifo.frame[16] = command_enable
	c.fifo.frame[17] = u8(index)
	c.command(interface_comm, flags_set_feature, 2, purpose, now)
}

fn (mut c Core) answer_pin(now u64) {
	mut t := unsafe { &c.transport }
	slot := unsafe { &t.pin[t.pin_first] }
	mut p := unsafe { &c.fifo.frame[16] }
	unsafe {
		p[0] = command_pin_answer
		p[1] = u8(pin_unknown)
		p[2] = u8(pin_unknown >> 8)
		p[3] = u8(pin_unknown >> 16)
		p[4] = u8(pin_unknown >> 24)
		for i in u32(0) .. slot.length {
			p[pin_answer_bytes + i] = slot.data[i]
		}
	}
	size := pin_answer_bytes + slot.length
	t.pin_first = (t.pin_first + 1) % u32(pins)
	t.pin_count--
	c.command(interface_comm, flags_set_feature, size, .answer_pin, now)
}

// What is worth a line when nothing happens.
fn (mut c Core) look_at_keyboard(keyboard u32, now u64) {
	mut t := unsafe { &c.transport }
	if keyboard >= interfaces || !c.faces[keyboard].announced {
		if !t.told_silence && now - t.since >= silence_us {
			t.told_silence = true
			c.note(.silence, c.fifo.received, c.fifo.good, c.fifo.dropped)
		}
		return
	}
	it := unsafe { &c.faces[keyboard] }
	if it.enabled && !it.ready && !t.told_not_ready && now - it.enabled_at >= ready_us {
		t.told_not_ready = true
		c.note(.not_ready, u64(keyboard), 0, 0)
	}
}

// A report of the keyboard's. The one that says which keys are down is laid out as the
// M1's: an ID, the modifiers, a reserved byte, six keys, and a byte with Eject in bit 0
// and Fn in the seven above it (the HID descriptor in this Mac's tree). What it is
// followed by, if anything, is none of ours, and neither are the others.
fn (mut c Core) keys(index u32, data &u8, size u32, out &u8, capacity u32, mode i32, now u64) u32 {
	// Linux has nobody to give a report to before the interface is enabled.
	if !c.faces[index].enabled || size < report_bytes || unsafe { data[0] } != report_keys {
		return 0
	}
	for i in u32(0) .. report_bytes {
		c.report[i] = unsafe { data[i] }
	}
	// The decoder takes the whole last byte for Fn.
	c.report[9] >>= 1
	if !c.transport.told_typed {
		c.transport.told_typed = true
		c.note(.typed, 0, 0, 0)
	}
	return u32(spicore.accept_report(&c.decoder, &c.report[0], now, mode, out, uint(capacity)))
}
