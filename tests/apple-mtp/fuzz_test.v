// SPDX-License-Identifier: GPL-2.0-only
// Copyright (c) 2026 Alexander Medvednikov
//
// Frames and messages with something wrong with them, thousands of each and the same ones
// each time: nothing is written outside of what it belongs in (the sanitizers), no
// register but those that may be, no call without an end, and afterwards the keyboard
// types.
module main

import machine
import rig

struct Random {
mut:
	state u64
}

fn (mut r Random) next() u64 {
	r.state ^= r.state << 13
	r.state ^= r.state >> 7
	r.state ^= r.state << 17
	return r.state
}

fn (mut r Random) below(n u64) int {
	return int((r.next() >> 11) % n)
}

// A frame of the MTP's that is right as a frame, with anything in it.
fn frame(mut random Random) []u8 {
	mut data := []u8{}
	match random.below(8) {
		0 {
			data = []u8{len: 22}
			data[0] = 0xf0
			data[3] = u8(random.below(18))
			name := ['keyboard', 'stm', 'multi-touch', 'actuator', 'comm'][random.below(5)]
			for i, letter in name {
				data[4 + i] = letter
			}
			data[20] = u8(random.below(2))
			for _ in 0 .. random.below(4) {
				data << machine.block(u16(random.below(9)), []u8{len: random.below(60), init: u8(index)})
			}
		}
		1 {
			data = [u8(0xf1), u8(random.below(18)), 0, 0]
		}
		2 {
			data = []u8{len: random.below(90)}
			if data.len > 0 {
				data[0] = 0xa0
			}
		}
		3 {
			data = [u8(0xb4), 2]
		}
		4 {
			data = [u8(0x10), 0, 0xac, 5, 0, 0, 0, 0, 0, 0, 0, 0]
		}
		else {
			data = []u8{len: random.below(40)}
			for i in 0 .. data.len {
				data[i] = u8(random.next())
			}
			if data.len > 0 && random.below(2) == 0 {
				data[0] = 1
			}
		}
	}
	return data
}

fn test_mutated_frames() {
	for seed in 1 .. 17 {
		mut random := Random{
			state: u64(seed) * 0x9e3779b97f4a7c15
		}
		// Some from the start, some with a keyboard that types.
		mut r := if seed % 2 == 0 { rig.started() } else { rig.typing() }
		r.m.lenient = true
		r.mode = i32(seed % 4)
		for _ in 0 .. 600 {
			data := frame(mut random)
			channel := [u8(0x11), 0x12, 0x12, 0x12, 0x00, u8(random.below(256))][random.below(6)]
			flags := [u8(0), 0, 0x80, 0x81, u8(random.below(256))][random.below(5)]
			r.m.frame(channel, u8(random.below(4)), u8([0, 0, 0, 2, 3, random.below(20)][random.below(6)]),
				flags, u32(random.below(2)) * u32(random.next()), data.data, u32(data.len))
			length := r.m.fifo.count
			if length != 0 && random.below(3) == 0 {
				for _ in 0 .. 1 + random.below(3) {
					r.m.spoil(u32(random.below(u64(length))), u8(1) << random.below(8))
				}
			}
			if random.below(40) == 0 {
				mut noise := []u8{len: random.below(300)}
				for i in 0 .. noise.len {
					noise[i] = u8(random.next())
				}
				r.m.push_bytes(noise)
			}
			if random.below(4) == 0 {
				r.m.fifo.piece = u32(1 + random.below(90))
				r.m.fifo.piece_us = u64(random.below(800))
			}
			r.m.most = 0
			r.poll()
			assert r.m.most < 800
			r.m.pass(u64(random.below(5000)))
			if r.core.dead {
				assert r.core.stop.what == 'the FIFO holds no frames', r.said()
				break
			}
		}
		assert r.good(), '${seed}'
		if r.core.dead {
			continue
		}
		r.m.fifo.piece_us = 0
		r.m.fifo.arrived = r.m.fifo.count
		r.run(2_500_000)
		if seed % 2 == 0 {
			// Whatever it was told to take for a keyboard.
			continue
		}
		r.mode = 0
		r.press(0, [], false)
		r.poll()
		r.taken()
		r.press(0, [u8(30)], false)
		r.poll()
		assert r.taken().bytestr() == '1', '${seed}: ${r.said()}'
		assert r.good()
	}
}

fn test_mutated_bytes() {
	// A stream of good frames with a bit of it changed, at every place in turn.
	mut r := rig.typing()
	r.m.lenient = true
	for at in 0 .. 64 {
		for bit in 0 .. 8 {
			r.press(0, [u8(4)], false)
			r.press(0, [], false)
			r.m.spoil(u32(at), u8(1) << bit)
			r.run(2000)
			r.press(0, [u8(5)], false)
			r.press(0, [], false)
			r.run(5000)
			if r.m.fifo.count != 0 || !r.taken().bytestr().contains('b') {
				r.run(2_200_000)
				r.taken()
			}
			r.press(0, [u8(6)], false)
			r.press(0, [], false)
			r.run(2000)
			assert r.taken().bytestr() == 'c', '${at} ${bit}'
		}
	}
	assert !r.core.dead
	assert r.good()
}

fn test_messages_of_every_kind() {
	mut random := Random{
		state: 0x1234567
	}
	mut r := rig.typing()
	r.m.lenient = true
	mut sent := 0
	for _ in 0 .. 6000 {
		endpoint := [0, 2, 4, 8, 1, random.below(256)][random.below(6)]
		mut word := random.next()
		if random.below(2) == 0 {
			word = u64(random.below(16)) << 52 | (random.next() & 0xf_ffff_ffff_ffff)
		}
		if random.below(4) == 0 {
			word &= u64(0xfff0_0000_0000_0000) | u64(random.below(0x10000))
		}
		kind := (word >> 52) & 0xff
		// A crash is one, and an RTKit of another version as well.
		if (endpoint == 1 && kind == 1) || (endpoint == 0 && kind == 1) {
			continue
		}
		r.m.mtp_send(word, u32(endpoint))
		sent++
		if random.below(3) == 0 {
			r.m.most = 0
			r.poll()
			assert r.m.most < 800
		}
		for r.m.mtp.out_count > 40 {
			r.poll()
		}
		if random.below(20) == 0 {
			r.m.mtp.depth = 1 + random.below(16)
		}
		assert !r.core.dead, r.said()
	}
	assert sent > 4000
	for _ in 0 .. 200 {
		r.poll()
	}
	r.press(0, [u8(4)], false)
	r.poll()
	assert r.taken().bytestr() == 'a'
	assert r.good()
}

fn test_messages_during_the_start() {
	for seed in 1 .. 400 {
		mut random := Random{
			state: u64(seed) * 0x2545f4914f6cdd1d
		}
		mut r := rig.new()
		r.m.lenient = true
		r.m.mtp.latency = 100
		for i in 0 .. 12 {
			endpoint := [0, 0, 1, 2, 4, 8][random.below(6)]
			mut word := u64(random.below(13)) << 52 | (random.next() & 0xf_ffff_ffff_ffff)
			if random.below(2) == 0 {
				word &= u64(0xfff0_0000_0000_0000) | u64(random.below(0x1000))
			}
			r.m.later(u64(random.below(3000)), .send, word, u64(endpoint), 0)
			_ = i
		}
		r.m.found(machine.Found.asleep)
		began := r.m.us()
		ok := r.core.start()
		assert r.m.us() - began < 5_000_000
		if ok {
			r.run(10000)
		} else {
			assert r.core.dead && r.core.stop.what != ''
		}
		// Only what it may do with the DART and the CPU, whatever it is told.
		assert r.m.fails.filter(!it.contains('FIFO is written')).len == 0, '${seed} ${r.said()}'
	}
}
