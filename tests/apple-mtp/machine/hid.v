// SPDX-License-Identifier: GPL-2.0-only
// Copyright (c) 2026 Alexander Medvednikov
//
// The firmware's side of the HID transport, from dockchannel-hid.c and m1n1's fw/mtp.py:
// it announces its interfaces, acknowledges commands, says which interface is ready, asks
// for pins, and reports.
module machine

pub struct Face {
pub mut:
	number     u8
	name       string
	descriptor []u8
	pin        string
	packets    int = 1
	// What has been done with it.
	enabled   int
	sequence  u8
	in_flight bool
	given_up  u64 // when the host stops waiting
	flags     u8
	first     u8
}

pub struct Command {
pub:
	face  u8
	flags u8
	data  []u8
	at    u64
}

pub struct Hid {
pub mut:
	faces []Face
	// Frames that arrived, in full.
	commands []Command
	logging  bool = true
	scratch  [70000]u8
	data     [4096]u8
	latency  u64 = 400
	talking  bool
	// What each is answered with, or that it is not.
	stm_code          u32
	stm_mute          bool
	stm_never         bool // enabled, and never ready
	stm_missing       bool
	keyboard_code     u32
	keyboard_mute     bool
	keyboard_never    bool
	keyboard_missing  bool
	id_code           u32
	id_mute           bool
	id                []u8 = [u8(0), 0xac, 0x05, 0x54, 0x03, 0x12, 0x34, 0, 0, 40, 12]
	acknowledge_wrong int  // one more wrong acknowledgement before each
	pin_before_ready  bool // STM asks for its pin before it is ready
	pins              [64][]u8
	pins_first        int
	pins_count        int
	pins_answered     int
	enabled_order     []u8
	ready_first       bool
}

pub const pin_error = [u8(0x0d), 0xf0, 0x00, 0xe0]

// The interfaces of a J716c, in the order of their numbers.
fn (mut h Hid) init() {
	h.faces = [
		Face{
			number: 0
			name:   'comm'
		},
		Face{
			number:     1
			name:       'multi-touch'
			descriptor: []u8{len: 110, init: u8(index)}
			pin:        'afe-reset'
		},
		Face{
			number:     2
			name:       'keyboard'
			descriptor: keyboard_descriptor.clone()
		},
		Face{
			number:     3
			name:       'stm'
			descriptor: []u8{len: 51, init: u8(0xff - index)}
			pin:        'stm-reset'
		},
		Face{
			number:     4
			name:       'actuator'
			descriptor: []u8{len: 45, init: u8(index)}
		},
		Face{
			number:     5
			name:       'tp-accel'
			descriptor: []u8{len: 34, init: u8(index)}
		},
	]
	h.commands = []Command{cap: 1024}
	h.enabled_order = []u8{cap: 16}
}

// What the keyboard of a J716c says it reports (HIDDescriptor in its tree).
pub const keyboard_descriptor = [u8(0x05), 0x01, 0x09, 0x06, 0xa1, 0x01, 0x85, 0x01, 0x05, 0x07,
	0x19, 0xe0, 0x29, 0xe7, 0x15, 0x00, 0x25, 0x01, 0x75, 0x01, 0x95, 0x08, 0x81, 0x02, 0x95, 0x01,
	0x75, 0x08, 0x81, 0x01, 0x95, 0x05, 0x75, 0x01, 0x05, 0x08, 0x19, 0x01, 0x29, 0x05, 0x91, 0x02,
	0x95, 0x01, 0x75, 0x03, 0x91, 0x03, 0x95, 0x06, 0x75, 0x08, 0x15, 0x00, 0x26, 0xff, 0x00, 0x05,
	0x07, 0x19, 0x00, 0x29, 0xff, 0x81, 0x00, 0x05, 0x0c, 0x75, 0x01, 0x95, 0x01, 0x09, 0xb8, 0x15,
	0x00, 0x25, 0x01, 0x81, 0x02, 0x05, 0xff, 0x09, 0x03, 0x75, 0x07, 0x95, 0x01, 0x81, 0x02, 0xc0]

pub fn (m &Machine) face(name string) int {
	for i, f in m.hid.faces {
		if f.name == name {
			return i
		}
	}
	return -1
}

fn (mut m Machine) hid_talk() {
	m.hid.talking = true
	mut at := u64(0)
	for i, f in m.hid.faces {
		if i == 0 || (f.name == 'stm' && m.hid.stm_missing)
			|| (f.name == 'keyboard' && m.hid.keyboard_missing) {
			continue
		}
		for packet in 0 .. f.packets {
			m.later(m.hid.latency + at, .announce, u64(i), u64(packet), 0)
			at += 10
		}
	}
}

pub fn (mut m Machine) announcement(number u8, name string, more bool, blocks []u8) {
	mut data := []u8{len: 22}
	data[0] = 0xf0
	data[1] = 1
	data[3] = number
	for i in 0 .. 16 {
		// Nothing says that what is behind the name is zero.
		data[4 + i] = if i < name.len {
			name[i]
		} else if i == name.len {
			u8(0)
		} else {
			u8(0x99)
		}
	}
	data[20] = u8(more)
	data[21] = 0x33
	data << blocks
	m.frame(0x12, 0x5a, 0, 0x00, 0, data.data, u32(data.len))
}

pub fn block(kind u16, data []u8) []u8 {
	mut result := [u8(kind), u8(kind >> 8), u8(data.len), u8(data.len >> 8)]
	result << data
	return result
}

pub fn pin_block(number u16, name string) []u8 {
	mut data := []u8{len: 36}
	put16(mut data, 2, u32(number))
	for i, c in name {
		data[4 + i] = c
	}
	return block(1, data)
}

// The descriptor in the first packet, the rest in the last.
fn (mut m Machine) hid_announce(index int, packet int) {
	f := m.hid.faces[index]
	last := packet == f.packets - 1
	mut blocks := []u8{}
	if packet == 0 {
		blocks << block(0, f.descriptor)
	}
	if last {
		if f.pin.len != 0 {
			blocks << pin_block(u16(f.number) + 10, f.pin)
		}
		blocks << block(7, 'Apple Internal Keyboard / Trackpad\x00'.bytes())
		blocks << block(2, [u8(1), 2, 3, 4, 5, 6])
		// And nothing after that counts.
		blocks << block(0, []u8{len: 4})
	}
	m.announcement(f.number, f.name, !last, blocks)
}

fn (mut m Machine) hid_ready(index int) {
	data := [u8(0xf1), m.hid.faces[index].number, 0, 0]
	m.frame(0x12, 0x66, 0, 0x00, 0, data.data, 4)
}

// The MTP wants a pin moved.
pub fn (mut m Machine) ask_pin(data []u8) {
	if m.hid.pins_count >= 64 {
		panic('too many pins')
	}
	m.hid.pins[(m.hid.pins_first + m.hid.pins_count) % 64] = data
	m.hid.pins_count++
	m.frame(0x12, 0x21, 0, 0x00, 0, data.data, u32(data.len))
}

pub fn (mut m Machine) report(number u8, data []u8) {
	m.frame(0x12, 0x10, number, 0x00, 0, data.data, u32(data.len))
}

// A frame of the host's has arrived as a whole, in fifo.frame.
fn (mut m Machine) hid_take(length u32) {
	p := unsafe { &m.fifo.frame[0] }
	mut index := -1
	for i in 0 .. m.hid.faces.len {
		if m.hid.faces[i].number == unsafe { p[5] } {
			index = i
		}
	}
	if index < 0 || unsafe { p[1] } != 0x11 || length < 20 || unsafe { p[6] | p[7] } != 0 {
		m.protest('a frame for nobody')
		return
	}
	flags := unsafe { p[8] }
	size := unsafe { u32(p[10]) | u32(p[11]) << 8 }
	if unsafe { p[9] | p[12] | p[13] | p[14] | p[15] } != 0 || size == 0
		|| ((size + 3) & ~u32(3)) + 20 != length {
		m.protest('a command of ${size} bytes in a frame of ${length}')
		return
	}
	for i in size .. length - 20 {
		if unsafe { p[16 + i] } != 0 {
			m.protest('a command is padded with ${unsafe { p[16 + i] }}')
		}
	}
	mut f := unsafe { &m.hid.faces[index] }
	if f.in_flight && m.us() < f.given_up {
		m.protest('two commands to interface ${f.number} at once')
	}
	if unsafe { p[4] } != f.sequence {
		m.protest('command ${f.sequence} of interface ${f.number} has the number ${unsafe { p[4] }}')
	}
	f.sequence++
	f.in_flight = true
	f.given_up = m.us() + 999_000
	f.flags = flags
	f.first = unsafe { p[16] }
	if m.hid.logging {
		mut data := []u8{len: int(size)}
		C.memcpy(data.data, unsafe { p + 16 }, uint(size))
		m.hid.commands << Command{f.number, flags, data, m.us()}
	}
	data := unsafe { p + 16 }
	if f.name == 'comm' && flags == 0x80 && unsafe { data[0] } == 0xb4 && size == 2 {
		m.hid_enable(unsafe { data[1] })
	} else if f.name == 'comm' && flags == 0x80 && unsafe { data[0] } == 0xa1 && size >= 5 {
		m.hid_pin(data, size)
	} else if f.name == 'stm' && flags == 0x81 && size == 1 && unsafe { data[0] } == 0x10 {
		m.hid_identify(index)
	} else {
		m.protest('interface ${f.number} is sent ${unsafe { data[0] }:x} with ${flags:x}, ${size} bytes')
	}
}

fn (mut m Machine) hid_enable(number u8) {
	mut h := unsafe { &m.hid }
	for i in 0 .. h.faces.len {
		mut f := unsafe { &h.faces[i] }
		if f.number != number {
			continue
		}
		f.enabled++
		h.enabled_order << number
		if f.enabled > 1 {
			m.protest('interface ${number} is enabled again')
		}
		if f.name == 'stm' {
			if !h.stm_mute {
				m.later(h.latency, .acknowledge, 0, h.stm_code, 0)
			}
			if h.stm_code == 0 && !h.stm_never {
				if h.pin_before_ready {
					m.ask_pin([u8(0xa0), f.number, f.number + 10, 0, 3])
				}
				m.later(if h.ready_first { h.latency / 2 } else { h.latency * 4 }, .ready, u64(i), 0, 0)
			}
			return
		}
		if f.name == 'keyboard' {
			if !h.keyboard_mute {
				m.later(h.latency, .acknowledge, 0, h.keyboard_code, 0)
			}
			if h.keyboard_code == 0 && !h.keyboard_never {
				m.later(h.latency * 4, .ready, u64(i), 0, 0)
			}
			return
		}
		m.protest('interface ${number}, ${f.name}, is enabled')
		return
	}
	m.protest('interface ${number} is enabled, and there is none')
}

// The answer to a request for a pin: Linux's error, and the request.
fn (mut m Machine) hid_pin(data &u8, size u32) {
	if m.hid.pins_count == 0 {
		m.protest('a pin is answered that was not asked for')
		return
	}
	asked := m.hid.pins[m.hid.pins_first]
	m.hid.pins_first = (m.hid.pins_first + 1) % 64
	m.hid.pins_count--
	m.hid.pins_answered++
	mut same := int(size) == asked.len + 5
	for i in 0 .. 4 {
		same = same && unsafe { data[1 + i] } == pin_error[i]
	}
	for i in 0 .. asked.len {
		same = same && unsafe { data[5 + i] } == asked[i]
	}
	if !same {
		m.protest('a pin is answered wrongly')
	}
	m.later(m.hid.latency, .acknowledge, 0, 0, 0)
}

fn (mut m Machine) hid_identify(index int) {
	if !m.hid.id_mute {
		m.later(m.hid.latency, .acknowledge, u64(index), m.hid.id_code, 1)
	}
}

// What it acknowledges a command with: the same number, flags and first byte.
fn (mut m Machine) hid_acknowledge(index int, code u32, id u64) {
	mut f := unsafe { &m.hid.faces[index] }
	sequence := f.sequence - 1
	m.hid.data[0] = f.first
	mut length := u32(1)
	if id != 0 {
		for i in 0 .. m.hid.id.len {
			m.hid.data[1 + i] = m.hid.id[i]
		}
		length += u32(m.hid.id.len)
	}
	data := unsafe { &m.hid.data[0] }
	if m.hid.acknowledge_wrong & 1 != 0 {
		m.frame(0x11, sequence + 1, f.number, f.flags, 0x1111, data, length)
	}
	if m.hid.acknowledge_wrong & 2 != 0 {
		m.frame(0x11, sequence, f.number, f.flags ^ 1, 0x2222, data, length)
	}
	if m.hid.acknowledge_wrong & 4 != 0 {
		m.hid.data[0] ^= 0x80
		m.frame(0x11, sequence, f.number, f.flags, 0x3333, data, length)
		m.hid.data[0] ^= 0x80
	}
	if m.hid.acknowledge_wrong & 8 != 0 {
		m.frame_said(0x11, sequence, f.number, f.flags, 0x4444, data, length, 0)
		m.frame_said(0x11, sequence, f.number, f.flags, 0x4445, data, length, ((length + 3) & ~u32(3)) + 1)
		m.frame(0x11, sequence, f.number, f.flags, 0x4446, data, 0)
	}
	if m.hid.acknowledge_wrong & 16 != 0 {
		// On an interface that has nothing to acknowledge.
		m.frame(0x11, sequence, if f.number == 0 { u8(3) } else { u8(0) }, f.flags ^ 1, 0x5555, data, length)
	}
	if m.hid.acknowledge_wrong & 32 != 0 {
		// As a report, which it is not.
		m.frame(0x12, sequence, f.number, f.flags, 0x6666, data, length)
	}
	m.frame(0x11, sequence, f.number, f.flags, code, data, length)
	f.in_flight = false
}
