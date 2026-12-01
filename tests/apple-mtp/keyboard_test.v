// SPDX-License-Identifier: GPL-2.0-only
// Copyright (c) 2026 Alexander Medvednikov
//
// Typing: what comes out for the reports of an M5's keyboard, and that it is what the
// M1's driver makes of the same reports, in both of the decoder's modes.
module main

import machine
import rig

const key_a = u8(4)
const key_b = u8(5)
const key_tab = u8(43)
const key_caps = u8(57)
const shift = u8(2)
const control = u8(1)
const option = u8(4)
const command = u8(8)

fn typed(mut r rig.Rig, modifiers u8, held []u8, fn_ bool) string {
	r.press(modifiers, held, fn_)
	r.poll()
	return r.taken().bytestr()
}

// The report as the keyboard's descriptor lays it out: how many bits each field has, what
// it is for, and where it begins.
fn test_the_report_is_laid_out_as_the_descriptor_says() {
	d := machine.keyboard_descriptor
	mut page := u32(0)
	mut size := u32(0)
	mut count := u32(0)
	mut usage := u32(0)
	mut report := u32(0)
	mut bit := u32(0)
	mut fields := []string{}
	for i := 0; i < d.len; {
		item := d[i]
		length := if item & 3 == 3 { 4 } else { int(item & 3) }
		mut value := u32(0)
		for k in 0 .. length {
			value |= u32(d[i + 1 + k]) << (8 * k)
		}
		match item & 0xfc {
			0x04 { page = value }
			0x08 { usage = value }
			0x18 { usage = value }
			0x74 { size = value }
			0x84 { report = value }
			0x94 { count = value }
			0x80 {
				fields << '${page:x}:${usage:x} ${count}x${size} at ${bit / 8 + 1}.${bit % 8} of ${report}'
				bit += size * count
			}
			else {}
		}
		i += 1 + length
	}
	assert fields == ['7:e0 8x1 at 1.0 of 1', '7:e0 1x8 at 2.0 of 1', '7:0 6x8 at 3.0 of 1',
		'c:b8 1x1 at 9.0 of 1', 'ff:3 1x7 at 9.1 of 1']
	// With the number of the report that makes the ten bytes of a frame of 32, which is
	// what macOS expects of it as well (ReportSanitizations).
	assert bit / 8 + 1 == 10
	mut r := rig.typing()
	r.press(0, [key_a], false)
	assert r.m.fifo.count == 32
}

fn test_letters() {
	mut r := rig.typing()
	assert r.count(.typed) == 0
	assert typed(mut r, 0, [key_a], false) == 'a'
	assert r.count(.typed) == 1
	// Held, and another one as well.
	assert typed(mut r, 0, [key_a, key_b], false) == 'b'
	assert typed(mut r, 0, [key_b], false) == ''
	assert typed(mut r, 0, [], false) == ''
	assert typed(mut r, shift, [key_a], false) == 'A'
	assert typed(mut r, 0, [], false) == ''
	assert typed(mut r, control, [u8(6)], false) == '\x03'
	assert typed(mut r, 0, [], false) == ''
	assert typed(mut r, option, [key_a], false) == '\x1ba'
	assert typed(mut r, 0, [], false) == ''
	assert typed(mut r, command, [key_tab], false) == '\x1b[9;9u'
	assert typed(mut r, 0, [], false) == '\x1b[57444;1:3u'
	assert r.count(.typed) == 1
	assert r.good()
}

fn test_fn_and_eject() {
	mut r := rig.typing()
	// Fn and the arrows; Backspace.
	for pair in [['79', '\x1b[F'], ['80', '\x1b[H'], ['81', '\x1b[6~'], ['82', '\x1b[5~'],
		['42', '\x1b[3~']] {
		assert typed(mut r, 0, [u8(pair[0].int())], true) == pair[1]
		typed(mut r, 0, [], false)
	}
	assert typed(mut r, 0, [u8(79)], false) == '\x1b[C'
	typed(mut r, 0, [], false)
	// Eject is not Fn.
	r.m.report(2, rig.keys(0, [u8(79)], false, true))
	r.poll()
	assert r.taken().bytestr() == '\x1b[C'
	typed(mut r, 0, [], false)
	// Any of the seven bits is.
	for bit in 1 .. 8 {
		mut data := rig.keys(0, [u8(79)], false, true)
		data[9] = u8(1) << bit
		r.m.report(2, data)
		r.poll()
		assert r.taken().bytestr() == '\x1b[F', '${bit}'
		typed(mut r, 0, [], false)
	}
	// As a key of its own in the other mode.
	r.mode = 2
	assert typed(mut r, 0, [], true) == '\x1b[?255;1h'
	assert typed(mut r, 0, [], true) == ''
	assert typed(mut r, 0, [], false) == '\x1b[?255;0h'
	r.m.report(2, rig.keys(0, [], false, true))
	r.poll()
	assert r.taken() == []
	assert r.good()
}

fn test_caps_lock() {
	mut r := rig.typing()
	assert !r.core.caps_lock()
	assert typed(mut r, 0, [key_caps], false) == ''
	assert r.core.caps_lock()
	assert typed(mut r, 0, [], false) == ''
	assert typed(mut r, 0, [key_a], false) == 'A'
	assert typed(mut r, shift, [key_b], false) == 'b'
	typed(mut r, 0, [], false)
	// It is there after all else is let go of.
	typed(mut r, 0, [key_caps], false)
	assert !r.core.caps_lock()
	assert r.good()
}

fn test_rollover() {
	mut r := rig.typing()
	assert typed(mut r, 0, [u8(4), 5, 6, 7, 8, 9], false) == 'abcdef'
	// Too many: nothing is let go of, and nothing typed.
	assert typed(mut r, 0, [u8(1), 1, 1, 1, 1, 1], false) == ''
	assert typed(mut r, 0, [u8(4), 5, 6, 7, 8, 9], false) == ''
	assert typed(mut r, 0, [u8(9), 8, 10], false) == 'g'
	assert typed(mut r, 0, [], false) == ''
	assert r.good()
}

fn test_repeat() {
	mut r := rig.typing()
	assert typed(mut r, 0, [key_a], false) == 'a'
	r.run(490_000)
	assert r.taken() == []
	r.run(100_000)
	n := r.taken().len
	assert n >= 2 && n <= 4
	r.run(1_000_000)
	m := r.taken().len
	assert m >= 28 && m <= 31, '${m}'
	assert typed(mut r, 0, [], false) == ''
	r.run(1_000_000)
	assert r.taken() == []
	// Not for what was before a stall: one at a time.
	assert typed(mut r, 0, [key_b], false) == 'b'
	r.m.pass(3_000_000)
	assert r.poll() == 1
	assert r.taken().bytestr() == 'b'
	assert r.good()
}

fn test_the_cursor_keys_mode() {
	mut r := rig.typing()
	assert typed(mut r, 0, [u8(82)], false) == '\x1b[A'
	typed(mut r, 0, [], false)
	r.mode = 1
	assert typed(mut r, 0, [u8(82)], false) == '\x1bOA'
	typed(mut r, 0, [], false)
	r.mode = 2
	assert typed(mut r, shift, [u8(82)], false) == '\x1b[?225;1h\x1b[?82;1h'
	assert typed(mut r, 0, [], false) == '\x1b[?225;0h\x1b[?82;0h'
	assert r.good()
}

fn test_other_reports_of_the_keyboard() {
	mut r := rig.typing()
	for data in [[u8(0x52), 4], [u8(0x52), 4, 0, 4, 4, 4, 4, 4, 4, 4], [u8(9), 1], [u8(0x3f)],
		[]u8{len: 64, init: u8(0x3f)}, [u8(0)], [u8(1)], [u8(1), 0, 0, 4],
		[u8(1), 0, 0, 4, 0, 0, 0, 0, 0], []u8{}, [u8(0x81), 0, 0, 4, 0, 0, 0, 0, 0, 0]] {
		r.m.report(2, data)
		r.poll()
		assert r.taken() == [], data.hex()
	}
	assert r.count(.typed) == 0
	assert typed(mut r, 0, [key_a], false) == 'a'
	assert r.good()
}

// The decoder is the M1's, and so is what is typed, whatever happens on the keyboard.
fn test_the_m1_types_the_same() {
	for mode in [i32(0), 1, 2, 3] {
		mut r := rig.typing()
		mut m1 := &rig.M1{}
		r.mode = mode
		mut state := u32(12345 + mode)
		mut held := [u8(0), 0, 0, 0, 0, 0]
		mut modifiers := u8(0)
		mut fn_ := false
		mut total := 0
		for step in 0 .. 4000 {
			state = state * 1664525 + 1013904223
			draw := state >> 8
			mut reported := false
			what := draw % 8
			if what < 3 {
				// A key goes down or up.
				slot := int(draw >> 4) % 6
				held[slot] = if held[slot] != 0 { u8(0) } else { u8(4 + (draw >> 8) % 100) }
				reported = true
			} else if what == 3 {
				modifiers ^= u8(1) << ((draw >> 4) % 8)
				reported = true
			} else if what == 4 {
				fn_ = !fn_
				reported = true
			}
			mut data := rig.keys(modifiers, held, fn_, false)
			if draw >> 4 & 0xff == 7 {
				for i in 3 .. 9 {
					data[i] = 1
				}
			}
			if reported {
				r.m.report(2, data)
			}
			// The first thing a poll does is to look at the clock.
			now := (r.m.ns + 50) / 1000
			r.poll()
			if reported {
				m1.report(data, now, mode)
			}
			m1.tick(now, mode)
			got := r.taken()
			want := m1.taken()
			assert got == want, '${mode} ${step} ${data.hex()}'
			total += got.len
			r.m.pass(u64(1000 + draw % 40000))
		}
		assert total > 3000
		assert r.good()
	}
}

fn test_a_dead_mtp_holds_no_key() {
	for mode in [i32(0), 2] {
		mut r := rig.typing()
		r.mode = mode
		typed(mut r, command | shift, [key_a, key_tab], true)
		r.m.mtp_crash()
		r.poll()
		assert r.core.dead && r.core.stop.stage == .crashed
		if mode == 2 {
			assert r.taken().bytestr() == '\x1b[?225;0h\x1b[?227;0h\x1b[?255;0h\x1b[?4;0h\x1b[?43;0h'
		} else {
			assert r.taken().bytestr() == '\x1b[57444;1:3u'
		}
		r.run(2_000_000)
		assert r.taken() == []
		assert r.good()
	}
}

fn test_the_release_has_room() {
	// The call that fills the output and finds the MTP dead as well.
	mut r := rig.typing()
	r.mode = 2
	r.room = 200
	typed(mut r, 0xff, [u8(10), 11, 12, 13, 14, 15], true)
	r.press(0, [u8(20), 21, 22, 23, 24, 25], false)
	r.press(0xff, [u8(30), 31, 32, 33, 34, 35], true)
	// It dies over what comes after the frames.
	mut text := ''
	for i in 0 .. 400 {
		if i < 66 {
			r.m.push_bytes([]u8{len: 4096, init: u8(0x99)})
		}
		r.poll()
		text += r.taken().bytestr()
	}
	assert r.core.dead
	for key in [30, 31, 32, 33, 34, 35, 224, 231, 255] {
		assert text.contains('\x1b[?${key};1h') && text.contains('\x1b[?${key};0h'), '${key} ${text}'
	}
	assert text.count('\x1b[') == text.count('h')
	assert r.good()
}

fn test_small_outputs() {
	mut r := rig.typing()
	r.room = 1
	r.press(0, [key_a], false)
	r.press(0, [key_a, key_b], false)
	r.press(0, [], false)
	for _ in 0 .. 3 {
		r.poll()
	}
	assert r.taken().bytestr() == 'ab'
	// None at all: what does not fit is not typed, and nothing else is hurt.
	r.room = 0
	r.press(0, [key_a], false)
	r.poll()
	assert r.taken() == []
	r.room = 512
	assert typed(mut r, 0, [], false) == ''
	assert typed(mut r, 0, [key_b], false) == 'b'
	assert r.good()
	// Many at once, in as many calls as it takes: nothing is lost.
	r = rig.typing()
	r.mode = 2
	r.room = 256
	mut want := ''
	for key in 4 .. 90 {
		r.press(0xff, [u8(key)], true)
		r.press(0, [], false)
		want += '\x1b[?${key};1h'
	}
	mut got := ''
	for _ in 0 .. 400 {
		r.poll()
		text := r.taken().bytestr()
		for part in text.split('\x1b[?') {
			if part.ends_with(';1h') && part.int() < 100 {
				got += '\x1b[?' + part
			}
		}
	}
	assert got == want
	assert r.good()
}
