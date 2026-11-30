// SPDX-License-Identifier: GPL-2.0-only
// Copyright (c) 2026 Alexander Medvednikov
//
// Ethernet frames in both directions.
module main

import chip
import rig

const other = [u8(0x20), 0xde, 0xad, 0xbe, 0xef, 0x01]

fn up() &rig.Rig {
	mut t := rig.booted()
	t.up(chip.wpa2('Net', 'password', 1, 1, 36))
	assert t.good()
	return t
}

fn test_a_frame_each_way() {
	mut t := up()
	out := rig.frame(other, t.chip.mac, 1514, 1)
	assert t.send(out) == 0
	t.run(5000)
	assert t.chip.air == [out]
	assert chip.le(t.status_bytes(), 24, 8) == 1
	// Nothing waits.
	assert t.radio.poll() == 0 && t.read() == []
	into := rig.frame(t.chip.mac, other, 1514, 2)
	assert t.chip.deliver(into, 0, false)
	assert t.radio.poll() == 1
	assert t.radio.poll() == 1
	assert t.read() == into
	assert t.read() == []
	assert t.radio.poll() == 0
	assert chip.le(t.status_bytes(), 16, 8) == 1
	assert t.good()
	t.free()
}

fn test_what_is_put_before_a_frame() {
	mut t := up()
	for padding in 0 .. 16 {
		frame := rig.frame(t.chip.mac, other, 100 + padding, padding)
		assert t.chip.deliver(frame, padding, false)
		assert t.radio.poll() == 1
		assert t.read() == frame
	}
	// Where it begins is in the buffer, and the length still counts what would be before.
	for padding in [0, 2, 10] {
		frame := rig.frame(t.chip.mac, other, 300 + padding, padding)
		assert t.chip.deliver(frame, padding, true)
		assert t.radio.poll() == 1
		assert t.read() == frame
	}
	assert t.status(152) == 0
	assert t.good()
	t.free()
}

fn test_frames_that_are_not() {
	mut t := up()
	// A completion that is not of a whole frame, of one too short, or of one that is
	// longer than the kernel takes.
	short := rig.frame(t.chip.mac, other, 64, 1)
	assert t.chip.complete_received(short, 12, 64, 0, 0, 0)
	assert t.chip.complete_received(short, 12, 13, 0, 0x80, 0)
	assert t.chip.complete_received(short, 12, 14 + 4, 0, 0x80 | 5 << 12, 0)
	assert t.chip.complete_received(rig.frame(t.chip.mac, other, 1515, 1), 12, 1515, 0, 0x80, 0)
	assert t.chip.complete_received(short, 12, 4096, 0, 0x80, 0)
	// One that begins behind the end of its buffer, or ends there.
	mut far := [u8(0), 0, 1, 16]
	far << short
	assert t.chip.complete_received(far, 12, 64, 0, 0x80 | 1 << 24, 0)
	far[2], far[3] = 0xff, 0xff
	assert t.chip.complete_received(far, 12, 64, 0, 0x80 | 1 << 24, 0)
	chip.set(mut far, 2, 2, 4096 - 63)
	assert t.chip.complete_received(far, 12, 64, 0, 0x80 | 1 << 24, 0)
	assert t.status(232) == 0
	// These make no sense, but the buffer is known.
	assert t.chip.complete_received(short, 12, 4097, 0, 0x80, 0)
	assert t.chip.complete_received(short, 12, 0xffff, 0, 0x80, 0)
	assert t.chip.complete_received(short, 12, 64, 1, 0x80, 0)
	assert t.chip.deliver(short, 0, false)
	assert t.radio.poll() == 1
	assert t.read() == short
	assert t.read() == []
	assert t.status(152) == 11 && t.status(232) == 3
	// Every buffer is the device's again.
	assert t.chip.buffers() == 2047
	assert t.good()
	t.free()
}

fn test_the_frame_at_the_end_of_its_buffer() {
	mut t := up()
	short := rig.frame(t.chip.mac, other, 64, 1)
	mut bytes := []u8{len: 4096 - 64}
	chip.set(mut bytes, 2, 2, 4096 - 64)
	bytes << short
	assert t.chip.complete_received(bytes, 12, 64, 0, 0x80 | 1 << 24, 0)
	assert t.radio.poll() == 1
	assert t.read() == short
	assert t.good()
	t.free()
}

fn test_a_reader_that_is_too_small() {
	mut t := up()
	frame := rig.frame(t.chip.mac, other, 200, 1)
	assert t.chip.deliver(frame, 0, false)
	mut b := []u8{len: 300, init: 0xee}
	assert t.radio.read(b.data, 199) == -2
	assert t.radio.read(b.data, 0) == -2
	assert b.all(it == 0xee)
	assert t.radio.poll() == 1
	assert t.radio.read(b.data, 200) == 200
	assert b[..200] == frame && b[200..].all(it == 0xee)
	assert t.good()
	t.free()
}

fn test_receive_ring_wraps() {
	mut t := up()
	mut sent := 0
	mut got := 0
	for round in 0 .. 60 {
		for _ in 0 .. 1 + (round * 37) % 113 {
			assert t.chip.deliver(rig.frame(t.chip.mac, other, 60 + sent % 900, sent), sent % 3, sent % 5 == 0)
			sent++
		}
		// Some are left to the next round.
		for got < sent - round % 7 {
			assert t.read() == rig.frame(t.chip.mac, other, 60 + got % 900, got)
			got++
		}
		t.radio.poll()
	}
	assert sent > 3000
	for got < sent {
		assert t.read() == rig.frame(t.chip.mac, other, 60 + got % 900, got)
		got++
	}
	assert t.read() == []
	assert t.chip.buffers() == 2047
	assert t.status(152) == 0 && chip.le(t.status_bytes(), 16, 8) == u64(sent)
	assert t.good()
	t.free()
}

fn test_buffers_come_back_in_any_order() {
	mut t := up()
	for i in 0 .. 3000 {
		one := rig.frame(t.chip.mac, other, 60, 2 * i)
		two := rig.frame(t.chip.mac, other, 90, 2 * i + 1)
		assert t.chip.deliver_swapped(one, two)
		assert t.read() == two
		assert t.read() == one
	}
	assert t.read() == []
	assert t.chip.buffers() == 2047 && t.chip.distinct()
	assert t.good()
	t.free()
}

fn test_receive_ring_full() {
	mut t := up()
	mut sent := 0
	for t.chip.deliver(rig.frame(t.chip.mac, other, 60, sent), 0, false) {
		sent++
	}
	// All of its buffers.
	assert sent == 2047
	assert t.radio.poll() == 1
	for i in 0 .. sent {
		assert t.read() == rig.frame(t.chip.mac, other, 60, i)
	}
	assert t.read() == []
	assert t.chip.buffers() == 2047
	assert t.chip.deliver(rig.frame(t.chip.mac, other, 60, 7), 0, false)
	assert t.radio.poll() == 1
	assert t.read() == rig.frame(t.chip.mac, other, 60, 7)
	assert t.good()
	t.free()
}

// A descriptor the device has not read yet is not written over, which it would be in a
// ring that is full.
fn test_the_device_is_behind_with_its_descriptors() {
	mut t := up()
	frame := rig.frame(t.chip.mac, other, 60, 1)
	assert t.chip.deliver(frame, 0, false)
	behind := t.chip.index(3, 12) + 1
	t.chip.set_index(1, 12, behind % 2048)
	assert t.radio.poll() == 1
	assert t.read() == []
	assert t.chip.index(3, 12) == behind - 1
	t.chip.set_index(1, 12, t.chip.ring(12).cursor)
	assert t.read() == frame
	assert t.read() == []
	assert t.chip.buffers() == 2047 && t.chip.distinct()
	assert t.good()
	t.free()
}

fn test_the_device_is_told_of_the_buffers() {
	mut t := up()
	for i in 0 .. 100 {
		assert t.chip.deliver(rig.frame(t.chip.mac, other, 60, i), 0, false)
	}
	before := t.chip.doorbells[0x1050]
	for i in 0 .. 100 {
		assert t.read() == rig.frame(t.chip.mac, other, 60, i)
	}
	// Not for each of them, but before the reader is done.
	assert t.chip.doorbells[0x1050] - before == 3
	assert t.read() == []
	assert t.chip.doorbells[0x1050] - before == 4
	assert t.chip.buffers() == 2047
	assert t.read() == []
	assert t.chip.doorbells[0x1050] - before == 4
	assert t.good()
	t.free()
}

fn test_frames_without_a_network_are_dropped() {
	mut t := rig.booted()
	for i in 0 .. 5000 {
		assert t.chip.deliver(rig.frame(t.chip.mac, other, 60, i), 0, false)
		if i % 500 == 0 {
			assert t.radio.poll() == 0
		}
	}
	assert t.radio.poll() == 0 && t.read() == []
	assert t.status(152) == 5000 && chip.le(t.status_bytes(), 16, 8) == 0
	assert t.chip.buffers() == 2047
	// Nor does one from before a network come after it.
	assert t.chip.deliver(rig.frame(t.chip.mac, other, 60, 1), 0, false)
	t.up(chip.wpa2('Net', 'password', 1, 1, 36))
	assert t.read() == []
	frame := rig.frame(t.chip.mac, other, 60, 2)
	assert t.chip.deliver(frame, 0, false)
	assert t.read() == frame
	// Or one from after it.
	assert t.chip.deliver(frame, 0, false)
	t.chip.lose(0, 301)
	assert t.radio.poll() == 0
	assert t.read() == []
	t.run(5000)
	assert t.join('Net', 'password') == 0
	assert t.wait(5, 20000000)
	assert t.read() == []
	assert t.good()
	t.free()
}

fn test_a_frame_looked_at_before_the_network_is_lost() {
	mut t := up()
	frame := rig.frame(t.chip.mac, other, 200, 1)
	assert t.chip.deliver(frame, 0, false)
	mut b := []u8{len: 100}
	assert t.radio.read(b.data, 100) == -2
	t.chip.lose(0, 301)
	t.run(5000)
	assert t.radio.state() == 3
	t.chip.aps[0].rssi = -40
	assert t.join('Net', 'password') == 0
	assert t.wait(5, 20000000)
	next := rig.frame(t.chip.mac, other, 60, 2)
	assert t.chip.deliver(next, 0, false)
	assert t.read() == next
	assert t.good()
	t.free()
}

fn test_frames_that_are_not_sent() {
	mut t := rig.booted()
	frame := rig.frame(other, t.chip.mac, 60, 1)
	assert t.send(frame) == -7
	t.up(chip.wpa2('Net', 'password', 1, 1, 36))
	assert t.send(frame[..13].clone()) == -1
	assert t.send(rig.frame(other, t.chip.mac, 1515, 1)) == -1
	assert t.send([]) == -1
	// From somebody else.
	assert t.send(rig.frame(other, other, 60, 1)) == -1
	assert t.send(rig.frame(other, t.chip.mac, 14, 1)) == 0
	t.run(2000)
	assert t.chip.air.len == 1 && t.chip.air[0].len == 14
	t.chip.lose(0, 301)
	t.run(2000)
	assert t.send(frame) == -7
	assert t.good()
	t.free()
}

fn test_transmit_ring_wraps() {
	for group in [1, 2, 7, 64] {
		mut t := up()
		t.chip.group = group
		for i in 0 .. 5000 {
			mut result := t.send(rig.frame(other, t.chip.mac, 60 + i % 1400, i))
			if i % 300 == 299 {
				t.run(2000)
			}
			assert result == 0
		}
		t.run(5000)
		assert t.chip.air.len == 5000
		for i in 0 .. 5000 {
			assert t.chip.air[i] == rig.frame(other, t.chip.mac, 60 + i % 1400, i)
		}
		assert chip.le(t.status_bytes(), 24, 8) == 5000 && t.status(228) == 0
		assert t.good()
		t.free()
	}
}

fn test_transmit_ring_full() {
	mut t := up()
	t.chip.tx_hold = true
	mut sent := 0
	for t.send(rig.frame(other, t.chip.mac, 60, sent)) == 0 {
		sent++
	}
	// Until the device has taken them.
	assert sent == 2047
	assert t.send(rig.frame(other, t.chip.mac, 60, sent)) == -2
	t.run(2000)
	// The descriptors are free then; one buffer is.
	assert t.send(rig.frame(other, t.chip.mac, 60, sent)) == 0
	assert t.send(rig.frame(other, t.chip.mac, 60, sent)) == -2
	t.run(2000)
	assert t.send(rig.frame(other, t.chip.mac, 60, sent)) == -2
	// What became of them is there before the next frame is.
	t.chip.tx_hold = false
	t.chip.group = 5
	t.chip.complete_sent()
	assert t.send(rig.frame(other, t.chip.mac, 60, 2048)) == 0
	t.run(2000)
	assert t.chip.air.len == 2049
	for i in 0 .. 2048 {
		assert t.chip.air[i] == rig.frame(other, t.chip.mac, 60, i)
	}
	assert chip.le(t.status_bytes(), 24, 8) == 2049
	assert t.good()
	t.free()
}

fn test_frames_that_were_not_received() {
	mut t := up()
	t.chip.tx_status = 0x83
	assert t.send(rig.frame(other, t.chip.mac, 60, 1)) == 0
	t.run(2000)
	assert chip.le(t.status_bytes(), 24, 8) == 1 && t.status(228) == 0
	t.chip.tx_status = 1
	assert t.send(rig.frame(other, t.chip.mac, 60, 1)) == 0
	t.run(2000)
	assert chip.le(t.status_bytes(), 24, 8) == 1 && t.status(228) == 1
	assert t.radio.state() == 5
	assert t.good()
	t.free()
}

// A completion of a ring this is not is passed over.
fn test_completions_of_other_rings() {
	mut t := up()
	for _ in 0 .. 3 {
		head := t.chip.heads[76]
		t.chip.store(1, t.chip.window + 0x200000 + 32 * u64(head), [u8(0), 0, 24, 0, 9, 0, 9, 0])
		t.chip.heads[76] = head + 1
		t.chip.set_index(0, 192, head + 1)
	}
	assert t.send(rig.frame(other, t.chip.mac, 60, 1)) == 0
	t.run(2000)
	assert t.chip.air.len == 1 && chip.le(t.status_bytes(), 24, 8) == 1
	assert t.good()
	t.free()
}

// A count is there if one of two kinds of flags says so.
fn test_counted_completions() {
	for flags in [u8(1), 8, 9, 3, 15] {
		mut t := up()
		t.chip.tx_hold = true
		for i in 0 .. 6 {
			assert t.send(rig.frame(other, t.chip.mac, 60, i)) == 0
		}
		t.run(2000)
		assert t.chip.complete_frames(2, 2, flags)
		assert t.chip.complete_frames(3, 0, 0)
		assert t.chip.complete_frames(6, 3, flags)
		t.run(2000)
		assert t.radio.state() == 5
		assert chip.le(t.status_bytes(), 24, 8) == 6
		assert t.good()
		t.free()
	}
}

// Completions that make no sense are the end: a buffer the device may still read is not
// to be written to.
fn test_completions_that_make_no_sense() {
	for i, bad in [[u16(0), 0, 0]!, [u16(2049), 0, 0]!, [u16(0xffff), 0, 0]!, [u16(4), 0, 0]!,
		[u16(3), 4, 1]!, [u16(3), 2048, 1]!, [u16(3), 0xffff, 1]!, [u16(3), 0, 1]!, [u16(3), 1,
			0]!, [u16(3), 0, 8]!, [u16(3), 1, 10]!] {
		mut t := up()
		t.chip.tx_hold = true
		for j in 0 .. 3 {
			assert t.send(rig.frame(other, t.chip.mac, 60, j)) == 0
		}
		t.run(2000)
		assert t.chip.complete_frames(bad[0], bad[1], u8(bad[2]))
		assert t.radio.poll() == 0
		assert t.radio.state() == 6, 'completion ${i}'
		assert int(i32(t.status(4))) == -5
		assert t.good()
		t.free()
	}
}

// A frame cannot have been sent twice.
fn test_completions_that_come_twice() {
	mut t := up()
	t.chip.tx_hold = true
	assert t.send(rig.frame(other, t.chip.mac, 60, 1)) == 0
	t.run(2000)
	assert t.chip.complete_frames(1, 0, 0)
	assert t.radio.poll() == 0 && t.radio.state() == 5
	assert t.chip.complete_frames(1, 0, 0)
	assert t.radio.poll() == 0 && t.radio.state() == 6
	t.free()
}

// So many receive completions may be of no buffer, and no more.
fn test_receive_completions_that_make_no_sense() {
	mut t := up()
	short := rig.frame(t.chip.mac, other, 64, 1)
	for i in 0 .. 64 {
		if i % 2 == 0 {
			assert t.chip.complete_received(short, 12, 64, 0, 0x80, if i % 4 == 0 {
				u16(2048)
			} else {
				u16(0xffff)
			})
		} else {
			assert t.chip.complete_received(short, 13, 64, 0, 0x80, 0)
		}
	}
	assert t.chip.deliver(short, 0, false)
	assert t.radio.poll() == 1
	assert t.read() == short
	assert t.read() == []
	assert t.radio.state() == 5 && t.status(232) == 64
	// Those buffers are gone, and no other one is there twice for it.
	assert t.chip.buffers() == 2047 - 64
	assert t.chip.distinct()
	assert t.chip.complete_received(short, 13, 64, 0, 0x80, 0)
	assert t.read() == []
	assert t.radio.state() == 6 && int(i32(t.status(4))) == -5
	assert t.good()
	t.free()
}

fn test_a_completion_of_buffer_zero() {
	mut t := up()
	// Buffers are counted from one. What would be before the first is not looked at.
	t.chip.store(1, t.chip.window + 0xfff000, rig.frame(t.chip.mac, other, 64, 1))
	assert t.chip.deliver(rig.frame(t.chip.mac, other, 64, 2), 0, false)
	head := (t.chip.heads[15] + 2047) % 2048
	t.chip.store(1, t.chip.window + 0x240000 + 32 * u64(head) + 4, [u8(0), 0])
	assert t.read() == []
	assert t.status(232) == 1 && t.status(152) == 1
	t.free()
}

fn test_indices_that_make_no_sense() {
	for which in [207, 192] {
		for value in [u16(2048), 2049, 0x8000, 0xffff] {
			mut t := up()
			t.chip.set_index(0, which, value)
			assert t.radio.poll() == 0
			assert t.radio.state() == 6
			assert int(i32(t.status(4))) == -5
			assert t.good()
			t.free()
			// And without a network.
			t = rig.booted()
			t.chip.set_index(0, which, value)
			assert t.radio.poll() == 0
			assert t.radio.state() == 6
			t.free()
		}
	}
	// What the device has read of the rings it is given.
	for which in [12, 25] {
		for value in [u16(2048), 0xffff] {
			mut t := up()
			t.chip.set_index(1, which, value)
			assert t.send(rig.frame(other, t.chip.mac, 60, 1)) == 0
			assert t.chip.deliver(rig.frame(t.chip.mac, other, 60, 1), 0, false)
			t.chip.set_index(1, which, value)
			assert t.radio.poll() == 1
			assert t.read().len == 60
			t.free()
		}
	}
	for value in [u16(64), 0xffff] {
		mut t := rig.booted()
		t.chip.set_index(1, 1, value)
		assert t.radio.scan() == -5
		assert t.radio.state() == 6
		t.free()
	}
}

fn test_data_goes_on_during_a_scan() {
	mut t := up()
	assert t.radio.scan() == 0
	mut sent := 0
	mut got := 0
	for t.status(164) == 1 {
		assert t.send(rig.frame(other, t.chip.mac, 60, sent)) == 0
		assert t.chip.deliver(rig.frame(t.chip.mac, other, 60, sent), 0, false)
		sent++
		t.run(5000)
		for {
			frame := t.read()
			if frame.len == 0 {
				break
			}
			assert frame == rig.frame(t.chip.mac, other, 60, got)
			got++
		}
	}
	t.run(5000)
	assert sent > 100 && got == sent && t.chip.air.len == sent
	assert t.good()
	t.free()
}

// A command that takes long is waited for with the rings looked at.
fn test_events_during_a_command() {
	mut t := up()
	// More than there is room for, unless the driver makes it.
	for i in 0 .. 500 {
		t.chip.event(u64(i) * 1000, 0x80000030, 0)
		t.chip.packet(u64(i) * 1000, 4, 0x80000070, 0, 0, chip.beacon(t.chip.aps[0], 0x80, true))
	}
	t.chip.silent[0x1000f] = true
	for i in 0 .. 100 {
		assert t.send(rig.frame(other, t.chip.mac, 60, i)) == 0
	}
	assert t.radio.scan() == -4
	assert t.chip.overruns == 0
	assert t.chip.air.len == 100
	assert t.good()
	t.free()
}
