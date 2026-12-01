// SPDX-License-Identifier: GPL-2.0-only
// Copyright (c) 2026 Alexander Medvednikov
//
// The driver and the model of the machine put together, and what the tests do with them.
@[has_globals]
module rig

import apple.mtp.mtpcore
import apple.spi_keyboard.spicore
import machine

#include <stdlib.h>
#include <string.h>

fn C.malloc(uint) voidptr
fn C.memset(voidptr, i32, uint) voidptr

// The registers the M1's keyboard is on, which nothing here has.
@[export: 'vinix_mmio_read32']
fn rig_no_mmio_read32(_address voidptr) u32 {
	return 0
}

@[export: 'vinix_mmio_write32']
fn rig_no_mmio_write32(_address voidptr, _value u32) {
}

@[heap]
pub struct Rig {
pub mut:
	m    &machine.Machine
	core &mtpcore.Core
	out  [512]u8
	// Everything that was typed, and the steps that were told.
	typed []u8
	told  []mtpcore.Note
	mode  i32
	room  u32 = 512
	// Notes are taken by the hook while start() is at work.
	before int
}

fn rig_told(_context voidptr) {
	mut r := rig_now
	r.take_notes()
	r.before++
}

// The one made last: the hooks share a context, which is the machine's.
__global rig_now = &Rig(unsafe { nil })

pub fn (mut r Rig) take_notes() {
	mut note := mtpcore.Note{}
	for r.core.take_note(mut note) {
		r.told << note
	}
}

pub fn new() &Rig {
	mut m := machine.new()
	mut c := &mtpcore.Core{}
	c.hw.context = m
	c.hw.read32 = machine.read32
	c.hw.read64 = machine.read64
	c.hw.write32 = machine.write32
	c.hw.write64 = machine.write64
	c.hw.now_us = machine.now_us
	c.hw.delay_us = machine.delay_us
	c.hw.sleep_ms = machine.sleep_ms
	c.hw.barrier = machine.barrier
	c.hw.told = rig_told
	// Exactly as long as it has to be, for the sanitizer to see anything past it.
	buffer := C.malloc(uint(mtpcore.frame_bytes))
	C.memset(buffer, 0xee, uint(mtpcore.frame_bytes))
	c.board = mtpcore.Board{
		asc:            machine.asc_at
		mailbox:        machine.mailbox_at
		dart:           machine.dart_at
		dart_span:      machine.dart_length
		filter:         machine.filter_at
		filter_span:    machine.filter_span
		filter_list:    m.list.data
		filter_length:  u32(m.list.len)
		stream:         0
		dva:            machine.window_at
		dva_size:       machine.window_length
		tables:         m.tables
		tables_address: machine.tables_at
		tables_size:    machine.tables_length
		memory:         m.memory
		memory_address: machine.memory_at
		memory_size:    m.memory_length
		sram:           machine.sram_at
		sram_size:      machine.sram_length
		sram_registers: machine.sram_at
		interrupts:     machine.irq_at
		fifo:           machine.data_at
		fifo_size:      0x800
		free_mask:      0xfff
		buffer:         unsafe { &u8(buffer) }
		buffer_size:    mtpcore.frame_bytes
		has_stm:        true
	}
	mut r := &Rig{
		m:    m
		core: c
	}
	rig_now = r
	return r
}

// Started, with nothing said over the FIFO yet.
pub fn started() &Rig {
	mut r := new()
	r.m.found(.asleep)
	if !r.core.start() || r.m.fails.len != 0 {
		panic('start: ${r.said()}')
	}
	r.take_notes()
	return r
}

// With a keyboard that types.
pub fn typing() &Rig {
	mut r := started()
	r.run(50000)
	if r.core.stage != .running || r.m.fails.len != 0 {
		panic('typing: ${r.said()}')
	}
	return r
}

pub fn (mut r Rig) poll() int {
	r.m.polling = true
	r.m.accesses = 0
	for i in 0 .. 512 {
		r.out[i] = 0xcc
	}
	count := r.core.poll(unsafe { &r.out[0] }, r.room, r.mode)
	r.m.polling = false
	if r.m.fifo.partial() {
		r.m.complain('poll() leaves a frame half written')
	}
	if count > r.room {
		r.m.complain('poll() types ${count} bytes into ${r.room}')
	}
	for i in int(r.room) .. 512 {
		if r.out[i] != 0xcc {
			r.m.complain('poll() writes past the output')
			break
		}
	}
	for i in 0 .. int(count) {
		r.typed << r.out[i]
	}
	r.take_notes()
	return int(count)
}

// Lets the two run for a while, polled each millisecond.
pub fn (mut r Rig) run(us u64) {
	end := r.m.us() + us
	for r.m.us() < end {
		r.poll()
		r.m.pass(1000)
	}
	r.poll()
}

// What was typed since the last time.
pub fn (mut r Rig) taken() []u8 {
	result := r.typed.clone()
	r.typed.clear()
	return result
}

pub fn (r &Rig) count(event mtpcore.Event) int {
	return r.told.filter(it.event == event).len
}

pub fn (r &Rig) find(event mtpcore.Event) mtpcore.Note {
	for note in r.told {
		if note.event == event {
			return note
		}
	}
	return mtpcore.Note{}
}

pub fn (r &Rig) said() string {
	mut text := 'stage ${r.core.stage}, stop ${r.core.stop.stage} "${r.core.stop.what}" ${r.core.stop.address:x} ${r.core.stop.value:x}, typed ${r.typed}'
	for note in r.told {
		text += '\n  ${note.event} ${note.a:x} ${note.b:x} ${note.c:x}'
	}
	for fail in r.m.fails {
		text += '\n  COMPLAINT ${fail}'
	}
	return text
}

pub fn (r &Rig) good() bool {
	if r.m.fails.len != 0 {
		eprintln(r.said())
	}
	return r.m.fails.len == 0
}

// A report of the keyboard's as this Mac's keyboard makes it: Eject is bit 0 of the last
// byte and Fn the seven bits above it.
pub fn keys(modifiers u8, held []u8, fn_ bool, eject bool) []u8 {
	mut data := []u8{len: 10}
	data[0] = 1
	data[1] = modifiers
	for i, key in held {
		if i < 6 {
			data[3 + i] = key
		}
	}
	data[9] = u8(eject) | if fn_ { u8(2) } else { u8(0) }
	return data
}

pub fn (mut r Rig) press(modifiers u8, held []u8, fn_ bool) {
	r.m.report(r.keyboard(), keys(modifiers, held, fn_, false))
}

pub fn (r &Rig) keyboard() u8 {
	return r.m.hid.faces[r.m.face('keyboard')].number
}

// The M1's keyboard, as far as the report is concerned: a packet with a message with the
// report in it, through the path the SPI driver gives it (spi_keyboard.v).
@[heap]
pub struct M1 {
pub mut:
	d      spicore.Decoder
	packet [256]u8
	out    [512]u8
	typed  []u8
}

pub fn (mut m M1) report(data []u8, now u64, mode i32) {
	mut p := unsafe { &m.packet[0] }
	unsafe {
		C.memset(p, 0, 256)
		p[0] = 0x20
		p[1] = 1
		p[6] = 20
		p[8] = 0x10
		p[9] = 1
		p[14] = 10
		for i in 0 .. 10 {
			p[16 + i] = data[i]
		}
		// The M1's has no Eject, and its decoder takes the whole byte for Fn.
		p[25] = u8(data[9] & 0xfe)
		sum := spicore.crc16(p + 8, 18)
		p[26] = u8(sum)
		p[27] = u8(sum >> 8)
		all := spicore.crc16(p, 254)
		p[254] = u8(all)
		p[255] = u8(all >> 8)
	}
	n := spicore.decode_packet(&m.d, p, 256, now, mode, unsafe { &m.out[0] }, 512)
	for i in 0 .. int(n) {
		m.typed << m.out[i]
	}
}

pub fn (mut m M1) tick(now u64, mode i32) {
	n := spicore.repeat_key(&m.d, now, mode, unsafe { &m.out[0] }, 512)
	for i in 0 .. int(n) {
		m.typed << m.out[i]
	}
}

pub fn (mut m M1) taken() []u8 {
	result := m.typed.clone()
	m.typed.clear()
	return result
}
