// SPDX-License-Identifier: GPL-2.0-only
// Copyright (c) 2026 Alexander Medvednikov
//
// A firmware that crashes, says things that make no sense, or is stopped.
module main

import chip
import rand
import rig

const other = [u8(0x20), 0xde, 0xad, 0xbe, 0xef, 0x01]

fn up() &rig.Rig {
	mut t := rig.booted()
	t.up(chip.wpa2('Net', 'password', 1, 1, 36))
	return t
}

// The radio is no more, and nobody touches it.
fn gone(mut t rig.Rig) {
	assert t.radio.state() == 6
	assert t.status(0) == 6 && t.status(160) == 0 && t.status(164) == 0
	writes := t.chip.mmio_writes
	reads := t.chip.mmio_reads
	sum := t.chip.sum()
	assert t.radio.poll() == 0
	assert t.radio.scan() == -1
	assert t.join('Net', 'password') == -1
	assert t.switch_radio(0) == -1 && t.switch_radio(1) == -1
	assert t.radio.country(c'FI') == -1
	assert t.send(rig.frame(other, t.chip.mac, 60, 1)) == -7
	mut b := []u8{len: 1514}
	assert t.radio.read(b.data, 1514) == -7
	assert t.boot() == -2
	assert t.networks().len <= 32
	assert t.chip.mmio_writes == writes && t.chip.mmio_reads == reads
	assert t.chip.sum() == sum
}

fn test_crash() {
	mut t := up()
	t.chip.crash(1000)
	t.run(10000)
	assert int(i32(t.status(4))) == -3
	assert t.status(192) == 3
	gone(mut t)
	assert t.good()
	t.free()
	t = rig.booted()
	t.chip.stage_alpha = 0xffffffff
	assert t.radio.poll() == 0
	assert t.status(192) == 0xffffffff
	gone(mut t)
	t.free()
}

fn test_crash_during_a_command() {
	mut t := up()
	t.chip.crash(100)
	assert t.radio.scan() == -3
	assert int(i32(t.status(172))) == -3
	gone(mut t)
	t.free()
	t = up()
	t.chip.crash(100)
	assert t.switch_radio(0) == -3
	gone(mut t)
	t.free()
	t = up()
	t.chip.crash(100)
	assert t.join('Net', 'password') == -3
	gone(mut t)
	t.free()
}

fn test_crash_during_a_scan_or_a_join() {
	mut t := rig.booted()
	assert t.radio.scan() == 0
	t.chip.crash(100000)
	t.run(200000)
	assert int(i32(t.status(172))) == -3
	gone(mut t)
	t.free()
	t = rig.booted()
	t.chip.aps << chip.wpa2('Net', 'password', 1, 1, 36)
	t.chip.aps[0].mute = true
	assert t.radio.scan() == 0
	assert t.wait_scan(20000000)
	assert t.join('Net', 'password') == 0
	t.chip.crash(100000)
	t.run(200000)
	assert t.status(216) == 8
	key := chip.pmk_of('password', 'Net')
	assert !t.chip.holds(key)
	gone(mut t)
	t.free()
}

fn test_stop() {
	mut t := up()
	assert t.send(rig.frame(other, t.chip.mac, 60, 1)) == 0
	assert t.chip.deliver(rig.frame(t.chip.mac, other, 60, 1), 0, false)
	t.radio.stop()
	assert t.good()
	assert !t.chip.mastered[0] && !t.chip.mastered[1] && !t.chip.mastered[2]
	assert int(i32(t.status(4))) == -7
	// From here on the model complains of everything.
	t.chip.stopped = true
	gone(mut t)
	t.radio.stop()
	gone(mut t)
	assert t.chip.fails.len == 0
	t.free()
}

fn test_stop_while_busy() {
	// At a scan, at a join with its key not taken yet, and when the firmware is gone.
	for what in 0 .. 4 {
		mut t := rig.booted()
		t.chip.aps << chip.wpa2('Net', 'password', 1, 1, 36)
		assert t.radio.scan() == 0
		if what > 0 {
			assert t.wait_scan(20000000)
		}
		if what == 1 {
			t.chip.aps[0].mute = true
			assert t.join('Net', 'password') == 0
		} else if what == 2 {
			assert t.join('Nett', 'password') == 0
		} else if what == 3 {
			t.chip.crash(10)
			t.run(1000)
		}
		t.radio.stop()
		t.chip.stopped = true
		gone(mut t)
		key := chip.pmk_of('password', 'Net')
		assert !t.chip.holds(key) && !t.chip.holds('password'.bytes())
		assert t.chip.fails.len == 0
		t.free()
	}
}

fn test_a_function_that_will_not_be_fenced() {
	mut t := up()
	t.chip.master_stuck[1] = true
	t.radio.stop()
	assert int(i32(t.status(4))) == -3
	t.chip.stopped = true
	gone(mut t)
	t.free()
}

// The lengths an event can have.
fn test_lengths() {
	for size in [0, 1, 23, 24, 25, 2047, 2048, 2049, 0x8000, 0xffff] {
		for ring in 2 .. 5 {
			mut t := rig.booted()
			mut p := []u8{len: 2048, init: u8(index)}
			chip.set(mut p, 0x10, 2, u64(size))
			t.chip.raw(0, ring, p)
			t.run(2000)
			assert t.radio.state() == 3
			assert t.status(232) == if size < 24 || size > 2048 { u32(1) } else { u32(0) }
			// The ring goes on.
			assert t.radio.scan() == 0
			assert t.wait_scan(20000000)
			assert t.good()
			t.free()
		}
	}
}

// Answers to nothing, to something else, and to a command that was answered already.
fn test_answers_that_are_not_waited_for() {
	mut t := rig.booted()
	t.chip.packet(0, 2, 0x1000f, 5, 99, [])
	t.run(2000)
	assert t.status(196) == 0
	// To the next one, by its number, and by its name.
	t.chip.packet(0, 2, 0x1000f, 5, t.chip.sequence + 2, [])
	t.chip.packet(0, 2, 0x10001, 5, t.chip.sequence + 1, [])
	t.chip.packet(0, 2, 0x4001000e, 5, t.chip.sequence + 1, [])
	assert t.radio.scan() == 0
	assert t.status(196) == 0
	t.chip.packet(0, 2, 0x1000f, 5, t.chip.sequence, [])
	assert t.wait_scan(20000000)
	assert t.status(172) == 0 && t.chip.scans.len == 2
	assert t.good()
	t.free()
}

// The end of a scan that is not under way does not end the next.
fn test_events_that_are_not_waited_for() {
	mut t := rig.booted()
	for id in [u32(0x80000005), 0x80000000, 0x80000001, 0x80000003, 0x80000004, 0x80000030, 0x80000050,
		0x80001234, 0xffffffff, 0xc0000005] {
		t.chip.event(0, id, 1)
		t.run(2000)
		assert t.radio.state() == 3 && t.status(164) == 0 && t.status(4) == 0
	}
	assert t.radio.scan() == 0
	t.run(100000)
	assert t.status(164) == 1
	assert t.wait_scan(20000000)
	assert t.good()
	t.free()
}

// A descriptor marked as used that was not given.
fn test_marks() {
	mut t := rig.booted()
	for ring in 2 .. 5 {
		for slot in 0 .. [0, 0, 192, 96, 192][ring] {
			t.chip.store(1, t.chip.window + 0x400000 + u64(ring - 1) * 0x20000 + u64(slot) * 16 + 15, [
				u8(0xff),
			])
		}
	}
	turns := t.chip.turns
	t.chip.strict = false
	for _ in 0 .. 10 {
		t.radio.poll()
	}
	assert t.chip.turns - turns < 100
	assert t.radio.state() == 3
	t.free()
}

// The events a firmware can send, as it would, with something wrong.
fn seeds(mut t rig.Rig) [][]u8 {
	mut list := [][]u8{}
	for ap in [chip.wpa2('Net', 'password', 1, 0, 6), chip.wpa3('Six', 'password', 2, 2, 37)] {
		mut more := ap
		more.extra = [u8(201), 17, 0x00, 13, 131, 29]
		more.extra << []u8{len: 13, init: 3}
		mut p := []u8{len: 24}
		p << chip.beacon(more, 0x80, true)
		chip.set(mut p, 0x10, 2, u64(p.len))
		chip.set(mut p, 0x14, 4, 0x80000070)
		list << p
	}
	for id in [u32(0x80000000), 0x80000001, 0x80000003, 0x80000004, 0x80000005, 0x80000030, 0x80000050,
		0x20000, 0x4001000f, 0x13] {
		mut p := []u8{len: 80, init: u8(index)}
		chip.set(mut p, 0xe, 2, 0)
		chip.set(mut p, 0x10, 2, 80)
		chip.set(mut p, 0x12, 2, t.chip.sequence)
		chip.set(mut p, 0x14, 4, id)
		list << p
	}
	return list
}

fn mutate(mut source rand.PRNG, original []u8) []u8 {
	mut p := original.clone()
	for _ in 0 .. 1 + source.intn(4) or { 0 } {
		at := source.intn(p.len) or { 0 }
		match source.intn(7) or { 0 } {
			0 { p[at] = u8(source.u32()) }
			1 { p[at] = 0xff }
			2 { p[at] = 0 }
			3 { p[at] ^= u8(1) << (source.intn(8) or { 0 }) }
			4 { chip.set(mut p, 0x10, 2, u64(source.u32())) }
			5 { chip.set(mut p, 0x10, 2, u64(24 + source.intn(2025) or { 0 })) }
			else {
				// The elements of a beacon.
				place := 24 + 0x60 + 36 + source.intn(120) or { 0 }
				if place < p.len {
					p[place] = u8(source.u32())
				}
			}
		}
	}
	return p
}

// Whatever the device writes, the driver neither reads nor writes beside what is its
// own (the sanitizers see to that), nor goes on for ever, nor says what it must not.
fn consistent(mut t rig.Rig) {
	s := t.status_bytes()
	state := chip.le(s, 0, 4)
	assert state in [u64(3), 4, 5, 6]
	assert chip.le(s, 160, 4) <= 1 && chip.le(s, 164, 4) <= 1
	assert chip.le(s, 168, 4) == u64(t.networks().len)
	assert int(i32(chip.le(s, 4, 4))) <= 0 && int(i32(chip.le(s, 172, 4))) <= 0
}

fn test_mutated_events() {
	mut source := rand.new_default()
	source.seed([u32(0x2026), 0x1130])
	mut t := rig.booted()
	mut done := 0
	mut faults := 0
	for done < 6000 {
		if t.radio.state() == 6 {
			faults++
			t.free()
			t = rig.booted()
			t.chip.aps << chip.wpa2('Net', 'password', 1, 1, 36)
		}
		t.chip.strict = false
		if t.status(164) == 0 && t.radio.state() == 3 && source.intn(3) or { 0 } == 0 {
			t.radio.scan()
		} else if t.radio.state() == 3 && source.intn(40) or { 0 } == 0 {
			t.join('Net', 'password')
		}
		list := seeds(mut t)
		for _ in 0 .. 25 {
			p := mutate(mut source, list[source.intn(list.len) or { 0 }])
			t.chip.raw(0, 2 + source.intn(3) or { 0 }, p)
			done++
		}
		turns := t.chip.turns
		t.radio.poll()
		assert t.chip.turns - turns < 2000
		consistent(mut t)
		mut frame := []u8{len: 1514}
		t.radio.read(frame.data, 1514)
		t.chip.pass(300000)
	}
	t.chip.check_unused()
	// Events alone never are the end of it.
	assert faults == 0, '${faults}'
	println('${done} events')
	t.free()
}

fn test_mutated_frames() {
	mut source := rand.new_default()
	source.seed([u32(0x2026), 0x1201])
	mut done := 0
	for done < 6000 {
		mut t := up()
		t.chip.strict = false
		for t.radio.state() != 6 && done < 6000 {
			done++
			frame := rig.frame(t.chip.mac, other, 60 + source.intn(1400) or { 0 }, done)
			kind := if source.intn(30) or { 0 } == 0 { u16(source.u32()) } else { u16(12) }
			cookie := if source.intn(30) or { 0 } == 0 { u16(source.u32()) } else { u16(0) }
			length := if source.intn(4) or { 0 } == 0 {
				u32(u16(source.u32()))
			} else {
				u32(frame.len)
			}
			word := if source.intn(30) or { 0 } == 0 { source.u32() } else { u32(0) }
			footer := if source.intn(2) or { 0 } == 0 { source.u32() } else { u32(0x80) }
			mut bytes := frame.clone()
			bytes[2], bytes[3] = u8(source.u32()), u8(source.u32()) & 0x1f
			t.chip.complete_received(bytes, kind, length, word, footer, cookie)
			mut out := []u8{len: 1514 + 16, init: 0xee}
			size := t.radio.read(out.data, 1514)
			assert size <= 1514 && out[1514..].all(it == 0xee)
			if size > 0 {
				assert out[size..].all(it == 0xee)
			}
			if source.intn(20) or { 0 } == 0 {
				t.radio.poll()
				consistent(mut t)
			}
		}
		t.chip.check_unused()
		t.free()
	}
}

fn test_mutated_completions_of_sent_frames() {
	mut source := rand.new_default()
	source.seed([u32(0x2026), 0x1202])
	mut faults := 0
	mut t := up()
	for done in 0 .. 300 {
		if t.radio.state() == 6 {
			faults++
			t.free()
			t = up()
		}
		t.chip.strict = false
		t.chip.tx_hold = true
		for i in 0 .. 1 + source.intn(5) or { 0 } {
			t.send(rig.frame(other, t.chip.mac, 60, done + i))
		}
		t.chip.pass(1000)
		last := t.chip.ring(25).cursor
		for _ in 0 .. 3 {
			wild := source.intn(3) or { 0 } == 0
			cookie := if wild {
				u16(source.u32())
			} else {
				u16(last - u16(source.intn(3) or { 0 }))
			}
			t.chip.complete_frames(cookie, if source.intn(3) or { 0 } == 0 {
				u16(source.u32())
			} else {
				u16(source.intn(3) or { 0 })
			}, u8(source.u32()))
		}
		turns := t.chip.turns
		t.radio.poll()
		assert t.chip.turns - turns < 5000
		consistent(mut t)
	}
	assert faults > 50
	t.free()
}

fn test_mutated_indices() {
	mut source := rand.new_default()
	source.seed([u32(0x2026), 0x1203])
	mut t := up()
	for _ in 0 .. 1500 {
		if t.radio.state() == 6 {
			t.free()
			t = up()
		}
		t.chip.strict = false
		array := source.intn(2) or { 0 }
		which := [0, 1, 2, 3, 4, 12, 25, 192, 207][source.intn(9) or { 0 }]
		if (array == 0 && which in [12, 25]) || (array == 1 && which > 191) {
			continue
		}
		value := if source.intn(2) or { 0 } == 0 {
			u16(source.u32())
		} else {
			u16(source.intn(2049) or { 0 })
		}
		t.chip.set_index(array, which, value)
		turns := t.chip.turns
		t.radio.poll()
		consistent(mut t)
		mut out := []u8{len: 1514}
		t.radio.read(out.data, 1514)
		t.send(rig.frame(other, t.chip.mac, 60, 1))
		if source.intn(20) or { 0 } == 0 {
			t.radio.scan()
		}
		assert t.chip.turns - turns < 8000
	}
	t.chip.check_unused()
	t.free()
}

// The answers the driver takes apart: the channels and the capabilities.
fn test_mutated_reports() {
	mut source := rand.new_default()
	source.seed([u32(0x2026), 0x1204])
	for i in 0 .. 120 {
		mut t := rig.new()
		t.chip.strict = false
		if i % 2 == 0 {
			mut list := t.chip.channels.clone()
			for _ in 0 .. 20 {
				list[source.intn(list.len) or { 0 }] = u8(source.u32())
			}
			t.chip.channels = list[..source.intn(list.len) or { 0 }].clone()
		} else {
			mut list := t.chip.capability.clone()
			for _ in 0 .. 4 {
				list[source.intn(list.len) or { 0 }] = u8(source.u32())
			}
			t.chip.capability = list[..1 + source.intn(list.len - 1) or { 0 }].clone()
		}
		if i == 118 {
			t.chip.channels = []u8{len: 2024, init: u8(source.u32())}
		}
		assert t.boot() == 0
		assert t.status(212) <= 101
		t.chip.channels = []
		t.radio.scan()
		consistent(mut t)
		t.free()
	}
}
