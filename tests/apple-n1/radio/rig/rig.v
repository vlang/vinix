// SPDX-License-Identifier: GPL-2.0-only
// Copyright (c) 2026 Alexander Medvednikov
//
// The driver and the model of the chip put together, and what the tests do with them.
module rig

import apple.n1.radio
import chip

@[heap]
pub struct Rig {
pub mut:
	chip  &chip.Chip
	radio &radio.Radio
	// Why the last wait() was over.
	waited u64
}

pub struct Lines {
pub mut:
	count  int
	failed []string
}

pub const lines = &Lines{}

// What the driver has to say is a format of at most three numbers.
fn log(format &char, _ u32, _ u32, _ u32) {
	text := unsafe { cstring_to_vstring(format) }
	mut l := unsafe { lines }
	l.count++
	if !text.starts_with('n1: ') || !text.ends_with('\n') || text.count('%') > 3
		|| text.count('%') != text.count('%u') + text.count('%x') {
		l.failed << text
	}
}

pub fn new() &Rig {
	mut c := chip.new()
	mut r := radio.new(c.bus(), c.mac.data)
	r.log = log
	return &Rig{
		chip:  c
		radio: r
	}
}

pub fn booted() &Rig {
	mut t := new()
	result := t.boot()
	if result != 0 {
		panic('boot: ${result} at ${t.radio.boot_stage()}: ${t.chip.fails}')
	}
	return t
}

pub fn (mut t Rig) boot() int {
	return int(t.radio.boot(t.chip.image.data, u64(t.chip.image.len), t.chip.platform))
}

pub fn (mut t Rig) free() {
	t.chip.free()
}

// Lets the two run for a while, polled each millisecond.
pub fn (mut t Rig) run(us u64) {
	end := t.chip.time + us
	for t.chip.time < end {
		t.radio.poll()
		t.chip.pass(1000)
	}
	t.radio.poll()
}

// Polls until the state is one, for so long at most.
pub fn (mut t Rig) wait(state u32, us u64) bool {
	begin := t.chip.time
	for t.chip.time < begin + us {
		t.radio.poll()
		if t.radio.state() == state {
			t.waited = t.chip.time - begin
			return true
		}
		t.chip.pass(1000)
	}
	t.waited = t.chip.time - begin
	return false
}

pub fn (mut t Rig) wait_scan(us u64) bool {
	begin := t.chip.time
	for t.chip.time < begin + us {
		t.radio.poll()
		if t.status(164) == 0 {
			t.waited = t.chip.time - begin
			return true
		}
		t.chip.pass(1000)
	}
	t.waited = t.chip.time - begin
	return false
}

pub fn (mut t Rig) status(at int) u32 {
	mut b := []u8{len: 256, init: 0xff}
	assert t.radio.status(b.data) == 0
	return u32(chip.le(b, at, 4))
}

pub fn (mut t Rig) status_bytes() []u8 {
	mut b := []u8{len: 256, init: 0xff}
	assert t.radio.status(b.data) == 0
	return b
}

pub struct Network {
pub:
	ssid    string
	secure  bool
	channel int
	rssi    int
	bssid   []u8
}

pub fn (mut t Rig) networks() []Network {
	mut b := []u8{len: 1552, init: 0xff}
	assert t.radio.networks(b.data) == 0
	assert chip.le(b, 0, 4) == 1
	mut list := []Network{}
	count := int(chip.le(b, 4, 4))
	assert count <= 32
	for i in 0 .. 32 {
		e := b[16 + 48 * i..64 + 48 * i].clone()
		if i >= count {
			assert e == []u8{len: 48}
			continue
		}
		assert e[0] <= 32 && e[1] <= 1 && e[6] == 0 && e[7] == 0 && e[14] == 0 && e[15] == 0
		assert e[16 + int(e[0])..].all(it == 0)
		list << Network{
			ssid:    e[16..16 + int(e[0])].bytestr()
			secure:  e[1] == 1
			channel: int(chip.le(e,
				2, 2))
			rssi:    int(i16(chip.le(e, 4, 2)))
			bssid:   e[8..14]
		}
		assert list.last().channel >= 1 && list.last().channel <= 233
		assert list.last().rssi >= -127 && list.last().rssi < 0
	}
	return list
}

pub fn request(ssid string, password string) []u8 {
	mut b := []u8{len: 104}
	chip.set(mut b, 0, 4, u64(ssid.len))
	chip.set(mut b, 4, 4, u64(password.len))
	for i, c in ssid.bytes() {
		if i < 32 {
			b[8 + i] = c
		}
	}
	for i, c in password.bytes() {
		if i < 64 {
			b[40 + i] = c
		}
	}
	return b
}

pub fn (mut t Rig) join(ssid string, password string) int {
	b := request(ssid, password)
	return int(t.radio.join(b.data))
}

pub fn (mut t Rig) switch_radio(on u32) int {
	b := [u8(on), u8(on >> 8), u8(on >> 16), u8(on >> 24)]
	return int(t.radio.radio(b.data))
}

// Joins a network that has been heard and waits for it.
pub fn (mut t Rig) up(ap chip.Ap) {
	t.chip.aps << ap
	assert t.radio.scan() == 0
	assert t.wait_scan(20000000)
	assert t.join(ap.ssid, ap.password) == 0
	if !t.wait(5, 20000000) {
		panic('not joined: ${t.status(4)} ${t.status(216)} ${t.chip.fails}')
	}
}

pub fn (mut t Rig) send(frame []u8) int {
	return int(t.radio.send(frame.data, u32(frame.len)))
}

// An Ethernet frame from or to this station.
pub fn frame(to []u8, from []u8, size int, seed int) []u8 {
	mut b := []u8{}
	b << to
	b << from
	b << [u8(0x08), 0x00]
	for i in 0 .. size - 14 {
		b << u8(i * 7 + seed + (seed >> 8) + (i >> 8))
	}
	return b
}

pub fn (mut t Rig) read() []u8 {
	mut b := []u8{len: 1514}
	size := t.radio.read(b.data, 1514)
	return if size > 0 { b[..int(size)] } else { []u8{} }
}

// Nothing to complain of, so far.
pub fn (mut t Rig) good() bool {
	if t.chip.window != 0 && t.chip.mastered[1] {
		t.chip.check_unused()
	}
	for line in t.chip.fails {
		println(line)
	}
	for line in lines.failed {
		println('not a line of the log: ${line}')
	}
	return t.chip.fails.len == 0 && lines.failed.len == 0
}
