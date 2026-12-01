// SPDX-License-Identifier: GPL-2.0-only
// Copyright (c) 2026 Alexander Medvednikov
//
// From what iBoot leaves to a firmware that is up: the filter, the DART, the CPU and
// RTKit, and every way that can end early.
module main

import apple.mtp.mtpcore
import machine
import rig

fn test_the_machine_comes_up() {
	mut r := rig.new()
	r.m.found(.asleep)
	assert r.core.start(), r.said()
	assert r.good()
	assert r.core.stage == .transport && r.core.started && !r.core.dead
	assert r.core.stop.what == ''
	m := r.m
	assert m.mtp.runs == 1 && m.mtp.on && m.mtp.agreed == 12
	assert m.mtp.started == [u32(1), 2, 3, 4, 8, 10]
	// Each step was told before the next was taken.
	events := r.told.map(it.event)
	assert events == [mtpcore.Event.filter, .translation, .processor, .hello, .buffer, .buffer,
		.buffer, .buffer, .power] || events == [mtpcore.Event.filter, .translation, .processor,
		.buffer, .buffer, .buffer, .buffer, .hello, .power], r.said()
	assert r.before == 9
	assert r.find(.filter).a == 9 && r.find(.filter).b == 0 && r.find(.filter).c == 0
	assert r.find(.translation).a == 0x0204 && r.find(.translation).b == 4
	assert r.find(.processor).a == 0x10 && r.find(.processor).b == 0x22
	assert r.find(.hello).a == 12 && r.find(.hello).b == 0x51f
	assert r.find(.power).a == 0x20 && r.find(.power).b == 0x20
	// It is all the MTP reaches of memory.
	assert r.m.reachable() == 128
	assert r.good()
	// The second time is no time.
	trace := m.trace.len
	assert !r.core.start()
	assert m.trace.len == trace
	assert r.good()
}

// The registers in order, as the references write them.
fn test_every_write_is_one_of_the_references() {
	mut r := rig.new()
	r.m.found(.asleep)
	assert r.core.start(), r.said()
	mut want := []machine.Write{}
	for i in 0 .. 9 {
		slot := u64(0x40 * i)
		want << machine.Write{.filter, slot + 4, 4, 0}
		want << machine.Write{.filter, slot + 8, 8, machine.word64(r.m.list.data, u64(52 * i))}
		want << machine.Write{.filter, slot + 16, 8, machine.word64(r.m.list.data, u64(52 * i + 8))}
		want << machine.Write{.filter, slot, 4, 0x31}
		want << machine.Write{.filter, slot + 32, 4, 1}
	}
	for i in 0 .. 16 {
		want << machine.Write{.dart, u64(0x1000 + 4 * i), 4, 0}
	}
	for i in 0 .. 16 {
		want << machine.Write{.dart, u64(0x1400 + 4 * i), 4, 0}
	}
	want << machine.Write{.dart, 0xc00, 4, 0xffffffff}
	want << machine.Write{.dart, 0x104, 4, 0}
	for i in 0 .. 16 {
		want << machine.Write{.dart, 0x80, 4, u64(0x8100 + i)}
	}
	want << machine.Write{.dart, 0xc00, 4, 0xffffffff}
	want << machine.Write{.dart, 0x1400, 4, u64(r.m.dart.root[0])}
	want << machine.Write{.dart, 0x1000, 4, 9}
	want << machine.Write{.dart, 0x80, 4, 0x8100}
	want << machine.Write{.irq, 0, 4, 0}
	want << machine.Write{.irq, 4, 4, 0xffffffff}
	want << machine.Write{.asc, 0x44, 4, 0x10}
	for i, w in want {
		assert r.m.trace[i] == w, '${i}'
	}
	assert r.m.trace[want.len..].all(it.place == .mailbox)
	assert r.m.dart.root[0] & 3 == 1
	assert r.good()
}

fn messages(r &rig.Rig) []string {
	return r.m.mtp.sent_by_us.map('${it.endpoint}:${it.word:x}')
}

fn test_every_message_is_one_of_linuxs() {
	mut r := rig.new()
	r.m.mtp.wants = [machine.Want{1, 0x40000, 0}, machine.Want{8, 0x10000, 0}]
	r.m.found(.asleep)
	assert r.core.start(), r.said()
	assert messages(r) == ['0:60000000000220', '0:200000000c000c', '0:80000000000001',
		'0:88000100000000', '0:50000100000002', '0:50000200000002', '0:50000300000002',
		'0:50000400000002', '0:50000800000002', '0:50000a00000002', '1:14010000004000',
		'8:110000010000044', '0:b0000000000020']
	assert r.good()
}

fn test_however_it_is_found() {
	for how in [machine.Found.asleep, .halted, .greeted] {
		mut r := rig.new()
		r.m.found(how)
		assert r.core.start(), '${how}: ${r.said()}'
		assert r.good()
		assert r.find(.processor).a == if how == .halted { u64(0) } else { u64(0x10) }
		r.run(50000)
		assert r.core.stage == .running, '${how}: ${r.said()}'
		assert r.good()
	}
}

fn test_a_power_state_told_before_does_not_count() {
	mut r := rig.new()
	r.m.mtp.ahead = [machine.Message{0x0070_0000_0000_0201, 0}]
	r.m.mtp.no_power = true
	r.m.found(.asleep)
	assert !r.core.start()
	assert r.core.stop.stage == .power && r.core.stop.what == 'its power is not told', r.said()
	assert r.good()
	r = rig.new()
	r.m.mtp.ahead = [machine.Message{0x0070_0000_0000_0201, 0}]
	r.m.found(.asleep)
	assert r.core.start(), r.said()
	assert r.find(.power).a == 0x20
	assert r.good()
}

fn test_versions() {
	for pair in [[u32(11), 12], [u32(12), 12], [u32(11), 11], [u32(1), 40], [u32(12), 13]] {
		mut r := rig.new()
		r.m.mtp.oldest = pair[0]
		r.m.mtp.newest = pair[1]
		r.m.found(.asleep)
		assert r.core.start(), '${pair}: ${r.said()}'
		assert r.find(.hello).a == if pair[1] < 12 { u64(pair[1]) } else { u64(12) }
		assert r.good()
	}
	for pair in [[u32(13), 14], [u32(1), 10], [u32(12), 11], [u32(0), 0], [u32(0xffff), 0xffff]] {
		mut r := rig.new()
		r.m.mtp.oldest = pair[0]
		r.m.mtp.newest = pair[1]
		r.m.found(.asleep)
		assert !r.core.start(), '${pair}'
		assert r.core.stop.stage == .hello && r.core.stop.what == 'a protocol that is not known'
		assert r.core.stop.value == 0x10_0000_0000_0000 | u64(pair[1]) << 16 | u64(pair[0])
		assert messages(r).len == 1
		assert r.count(.stopped) == 1
		assert r.good()
	}
}

fn test_endpoint_maps() {
	for parts in [[u64(0x51f)], [u64(0x1f), u64(0x1_0000_0001), 0x7_0000_ffff], [u64(0x7)], [u64(1)],
		[u64(0xffff_ffff)], [u64(0x1_0000_0000), 0x51f], [u64(0x406)], [u64(0x3), 0xc, 0x100]] {
		mut r := rig.new()
		r.m.mtp.parts = parts
		r.m.mtp.wants = []
		if parts == [u64(1)] {
			r.m.mtp.power_first = true
		}
		r.m.found(.asleep)
		assert r.core.start(), '${parts}: ${r.said()}'
		assert r.good()
	}
	// With nearly no room for what is sent.
	for depth in [1, 2, 3, 5] {
		mut r := rig.new()
		r.m.mtp.depth = depth
		r.m.mtp.parts = [u64(0xffff_ffff)]
		r.m.found(.asleep)
		assert r.core.start(), '${depth}: ${r.said()}'
		assert r.m.mtp.started == [u32(1), 2, 3, 4, 8, 10]
		assert r.good()
	}
}

fn test_the_power_may_come_before_the_endpoints() {
	mut r := rig.new()
	r.m.mtp.power_first = true
	r.m.mtp.wants = []
	r.m.found(.asleep)
	assert r.core.start(), r.said()
	assert r.good()
}

fn test_buffers() {
	// In its SRAM, at both ends of it: not answered.
	mut r := rig.new()
	r.m.mtp.wants = [machine.Want{1, 0x8000, machine.sram_at},
		machine.Want{2, 0x4000, machine.sram_at + machine.sram_length - 0x4000},
		machine.Want{4, 0x1000, machine.sram_at + 0x9000},
		machine.Want{8, 0x3000, machine.sram_at + 0x10000}]
	r.m.found(.asleep)
	assert r.core.start(), r.said()
	assert r.good()
	assert r.count(.buffer) == 4 && r.count(.no_buffer) == 0
	assert r.m.mtp.sent_by_us.all(it.endpoint == 0)
	assert r.find(.buffer).b == machine.sram_at && r.find(.buffer).c == 0x8000
	// Some here, some there, of odd sizes, and none at all.
	for wants in [
		[machine.Want{1, 0x1000, 0}, machine.Want{2, 0x8000, machine.sram_at + 0x100},
			machine.Want{4, 0xff000, 0}],
		[machine.Want{8, 0x12345, 0}, machine.Want{4, 0x5000, 0}, machine.Want{2, 0x1000, 0}],
		[machine.Want{8, 0xfffff, 0}],
		[]machine.Want{},
	] {
		r = rig.new()
		r.m.mtp.wants = wants
		r.m.found(.asleep)
		assert r.core.start(), '${wants}: ${r.said()}'
		assert r.good()
		assert r.count(.buffer) == wants.len
	}
	// What is not inside of the SRAM, or of nothing, or too much, it does not get. The
	// firmware then never comes up, and it is said why.
	for want in [machine.Want{1, 0x4000, machine.sram_at - 0x1000},
		machine.Want{2, 0x4000, machine.sram_at + machine.sram_length - 0x3000},
		machine.Want{4, 0x4000, 0x1000}, machine.Want{1, 0xff000, machine.sram_at},
		machine.Want{8, 0x4000, 0xffff_ffff_f000}, machine.Want{2, 0x1000, 0xfff_ffff_f000},
		machine.Want{1, 0, machine.sram_at}, machine.Want{2, 0, 0}, machine.Want{8, 0, 0},
		machine.Want{4, 0x4000, machine.memory_at}] {
		r = rig.new()
		r.m.mtp.wants = [want, machine.Want{4, 0x1000, 0}]
		// It waits for the answer that does not come.
		r.m.mtp.asked = 0
		r.m.found(.asleep)
		r.m.mtp.no_power = true
		assert !r.core.start(), '${want}'
		assert r.find(.no_buffer).a == u64(want.endpoint)
		assert r.find(.no_buffer).b == machine.request_of(want)
		assert r.core.stop.what == 'its power is not told'
		assert r.good()
	}
	// More than there is for it.
	r = rig.new()
	r.m.mtp.wants = [machine.Want{1, 0xff000, 0}, machine.Want{2, 0xff000, 0},
		machine.Want{4, 0x1000, 0}]
	r.m.found(.asleep)
	assert !r.core.start()
	assert r.count(.buffer) == 2 && r.count(.no_buffer) == 1
	assert r.good()
}

fn test_a_buffer_asked_for_again() {
	mut r := rig.started()
	given := messages(r).filter(it.starts_with('2:'))
	assert given.len == 1
	// The same once more is answered the same, another size or place is not.
	r.m.mtp_send(u64(1) << 52 | u64(8) << 44, 2)
	r.poll()
	assert messages(r).filter(it.starts_with('2:')) == [given[0], given[0]]
	before := messages(r).len
	for word in [u64(1) << 52 | u64(9) << 44, u64(1) << 52 | u64(8) << 44 | machine.sram_at,
		u64(1) << 52 | u64(4) << 44 | machine.window_at, u64(1) << 52] {
		r.m.mtp_send(word, 2)
		r.poll()
	}
	assert messages(r).len == before
	assert r.count(.no_buffer) == 4
	// The firmware can have that said so many times.
	for _ in 0 .. 100 {
		r.m.mtp_send(u64(1) << 52 | u64(9) << 44, 2)
		r.poll()
	}
	assert r.count(.no_buffer) == 8
	assert r.m.fails.len == 1 && r.m.fails[0].contains('endpoint 2 is sent')
}

fn test_the_memory_is_used_once() {
	mut r := rig.started()
	assert r.m.mtp.given_count == 4
	mut total := u64(0)
	for i in 0 .. 4 {
		total += r.m.mtp.given[i].size
	}
	assert total == 0x40000 + 0x8000 + 0x4000 + 0x10000
	assert r.good()
}

// Each wait that never comes to its end does, and says over what.
fn test_every_wait_ends() {
	// The MTP takes nothing.
	mut r := rig.new()
	r.m.mtp.depth = 0
	r.m.found(.asleep)
	began := r.m.us()
	assert !r.core.start()
	assert r.core.stop.stage == .hello && r.core.stop.what == 'it takes no message'
	assert r.core.stop.address == machine.mailbox_at + 0x110 && r.core.stop.value == 0x30001, r.said()
	assert r.m.us() - began < 600_000
	assert r.good()
	// No hello.
	r = rig.new()
	r.m.mtp.no_hello = true
	r.m.found(.asleep)
	assert !r.core.start()
	assert r.core.stop.stage == .hello && r.core.stop.what == 'no hello'
	assert r.core.stop.address == machine.mailbox_at + 0x114 && r.core.stop.value == 0x20001
	assert r.good()
	// A hello and nothing after it.
	r = rig.new()
	r.m.mtp.no_map = true
	r.m.found(.asleep)
	assert !r.core.start()
	assert r.core.stop.stage == .hello && r.core.stop.what == 'no endpoints', r.said()
	assert r.good()
	// A map, and no power.
	r = rig.new()
	r.m.mtp.no_power = true
	r.m.found(.asleep)
	assert !r.core.start()
	assert r.core.stop.stage == .power && r.core.stop.what == 'its power is not told'
	assert r.good()
	// No answer to ours.
	r = rig.new()
	r.m.mtp.no_ap = true
	r.m.found(.asleep)
	assert !r.core.start()
	assert r.core.stop.stage == .power && r.core.stop.what == 'ours is not acknowledged'
	assert r.good()
	// Another answer.
	for state in [u64(0), 0x10, 0x201, 0x220] {
		r = rig.new()
		r.m.mtp.ap = state
		r.m.found(.asleep)
		assert !r.core.start()
		assert r.core.stop.what == 'ours is acknowledged otherwise' && r.core.stop.value == state
		assert r.good()
	}
	// It stops taking messages, and the answer to its hello is all there was room for.
	r = rig.new()
	r.m.mtp.depth = 1
	r.m.mtp.deaf = true
	r.m.found(.greeted)
	start := r.m.us()
	assert !r.core.start()
	assert r.core.stop.stage == .hello && r.core.stop.what == 'it takes no message', r.said()
	assert r.m.us() - start < 600_000
	assert r.good()
	// The mailbox of one that ended is left alone.
	now := r.core.condition()
	assert now.control == 0x10 && now.status == 0x22 && now.outgoing == 0x10001 && now.incoming == 0x20001
	assert !now.refused && now.refused_where == 0
	r.m.dart.exceptions[0] = 0x8000
	assert !r.core.condition().refused
	r.m.dart.exceptions[0] = 1
	r.m.dart.fault = 0x101
	r.m.dart.fault_address = 0x1000_010c_1000
	fault := r.core.condition()
	assert fault.refused && fault.refused_how == 0x101 && fault.refused_where == 0x1000_010c_1000
	r.m.dart.exceptions[0] = 0
	trace := r.m.trace.len
	r.run(100000)
	assert r.m.trace.len == trace && r.typed.len == 0
	assert r.count(.stopped) == 1
	assert r.good()
}

fn test_the_iop_may_be_in_another_state() {
	// Linux does not look at it, and neither does this.
	mut r := rig.new()
	r.m.mtp.iop = 0x220
	r.m.found(.asleep)
	assert r.core.start(), r.said()
	assert r.find(.power).a == 0x220
	assert r.good()
}

fn test_a_crash_at_any_time() {
	mut seen := map[string]int{}
	for at in 0 .. 60 {
		mut r := rig.new()
		r.m.mtp.latency = 200
		r.m.found(.asleep)
		r.m.mtp.crash_at = r.m.us() + u64(at) * 100
		ok := r.core.start()
		if ok {
			r.run(30000)
		}
		// A crash before the endpoint is known of, or before it has a buffer, reads
		// otherwise.
		if r.core.stop.stage == .crashed {
			assert r.core.stop.what == 'its firmware'
			assert r.core.stop.value == 0x0014_0000_0000_0000
		}
		seen[r.core.stop.stage.str()]++
		assert r.core.dead || r.core.stop.what == '', r.said()
		trace := r.m.trace.len
		r.run(20000)
		if r.core.dead {
			assert r.m.trace.len == trace
			assert r.count(.stopped) == 1
		}
		assert r.good(), '${at}'
	}
	assert seen['crashed'] > 30
}

fn test_a_crash_is_heard_without_room_for_an_answer() {
	mut r := rig.typing()
	r.press(0, [u8(4)], false)
	r.poll()
	r.m.mtp.deaf = true
	for _ in 0 .. 20 {
		r.m.mtp_send(0x0050_0000_0000_0001, 2)
		r.poll()
	}
	assert !r.core.dead
	// Behind all that is not answered it would never be seen: here it is the next.
	r = rig.typing()
	r.m.mtp.deaf = true
	r.m.mtp.depth = 0
	r.m.mtp_crash()
	r.poll()
	assert r.core.dead && r.core.stop.stage == .crashed
	assert r.good()
}

fn test_a_crash_tells_why() {
	for placed in [true, false] {
		mut r := rig.new()
		address := if placed { machine.sram_at + 0x20000 } else { u64(0) }
		r.m.mtp.wants = [machine.Want{1, 0x1000, address}]
		r.m.found(.asleep)
		assert r.core.start(), r.said()
		mut log := []u8{len: 0x1000}
		word := fn (mut log []u8, at int, value u32) {
			for i in 0 .. 4 {
				log[at + i] = u8(value >> (8 * i))
			}
		}
		word(mut log, 0, 0x434c4845)
		word(mut log, 4, 1)
		word(mut log, 32, 0x43726720)
		word(mut log, 44, 64)
		word(mut log, 96, 0x43737472)
		word(mut log, 108, 16 + 4 + 16)
		for i, letter in 'xsum err\nhere\x00'.bytes() {
			log[116 + i] = letter
		}
		word(mut log, 132, 0x434c4845)
		put := fn [placed] (mut r rig.Rig, log []u8) {
			for i in 0 .. log.len / 4 {
				if placed {
					r.m.sram[(0x20000 / 4) + i] = machine.word32(log.data, u64(4 * i))
				} else {
					unsafe {
						(&u32(r.m.memory))[i] = machine.word32(log.data, u64(4 * i))
					}
				}
			}
		}
		text := fn (r &rig.Rig) string {
			mut out := []u8{len: 96}
			n := r.core.crash_text(out.data, 96)
			return out[..int(n)].bytestr()
		}
		put(mut r, log)
		assert text(r) == 'xsum err here'
		mut short := []u8{len: 96}
		assert r.core.crash_text(short.data, 4) == 4 && short[4] == 0
		// What makes no sense is no text, and nothing outside of the log is read.
		for change in [[0, 0x1234], [44, 0], [44, 15], [44, 0x2000], [44, 0xfffffff0], [44, 63],
			[108, 0x1000], [108, 12], [108, 0xfffffffc]] {
			mut bad := log.clone()
			word(mut bad, change[0], u32(change[1]))
			put(mut r, bad)
			assert text(r) == '', '${change}'
		}
		// No end of entries.
		mut endless := log.clone()
		for at := 32; at + 16 <= 0x1000; at += 16 {
			word(mut endless, at, 0x43726720)
			word(mut endless, at + 12, 16)
		}
		put(mut r, endless)
		assert text(r) == ''
		assert r.good()
	}
	// No buffer, no text.
	mut r := rig.new()
	r.m.mtp.wants = []
	r.m.found(.asleep)
	assert r.core.start()
	mut out := []u8{len: 96}
	assert r.core.crash_text(out.data, 96) == 0
	assert r.good()
}

fn test_notifications_are_acknowledged() {
	mut r := rig.typing()
	before := messages(r).len
	for word in [u64(0x0050_0000_0000_0000), 0x0050_0000_0000_0007, 0xf050_0000_0000_0001] {
		r.m.mtp_notify(word, 2)
	}
	r.m.mtp_notify(0x0080_0000_1234_0000, 4)
	r.m.mtp_notify(0x00c0_0000_0000_0001, 4)
	r.m.mtp_notify(0x0200_0000_0000_0123, 8)
	r.m.mtp_notify(0x0200_0000_ffff_ffff, 8)
	r.run(5000)
	assert r.m.mtp.owed_count == 0
	assert messages(r).len == before + 7
	// These have no answer: syslog's geometry, what is not known, OSLog's other lanes and
	// notifications, the debug endpoint and the application's.
	for message in [machine.Message{0x0080_0000_5000_0010, 2},
		machine.Message{0x0030_0000_0000_0000, 2}, machine.Message{0x0020_0000_0000_0000, 4},
		machine.Message{0x0200_0001_0000_0123, 8}, machine.Message{0x02ff_ffff_0000_0001, 8},
		machine.Message{0x0300_0000_0000_0001, 8}, machine.Message{0x0400_0000_0000_0001, 8},
		machine.Message{0x0500_0000_0000_0001, 8}, machine.Message{0x0001_0000_0000_0040, 3},
		machine.Message{0x0010_0000_0000_0000, 7}, machine.Message{0x0010_0000_0000_0000, 0x20},
		machine.Message{0x0010_0000_0000_0000, 0xff}, machine.Message{0x00c0_0000_0000_0000, 0},
		machine.Message{0x0050_0000_0000_0000, 1}, machine.Message{0x0020_0000_000c_000c, 0}] {
		r.m.mtp_send(message.word, message.endpoint)
	}
	r.run(5000)
	assert messages(r).len == before + 7
	assert r.core.stage == .running && !r.core.dead
	assert r.good()
	// More of them than one call takes, and more than there is room to answer at once.
	r.m.mtp.depth = 2
	for i in 0 .. 50 {
		r.m.mtp_notify(0x0050_0000_0000_0000 | u64(i), 2)
	}
	r.poll()
	r.run(20000)
	assert r.m.mtp.owed_count == 0
	assert r.good()
	// Without a buffer for it OSLog has nothing to have written.
	r = rig.new()
	r.m.mtp.wants = []
	r.m.found(.asleep)
	assert r.core.start()
	count := messages(r).len
	r.m.mtp_send(0x0200_0000_0000_0123, 8)
	r.poll()
	assert messages(r).len == count
	assert r.good()
}

fn test_a_firmware_that_starts_over_is_answered() {
	mut r := rig.typing()
	before := messages(r).len
	r.m.mtp.no_map = true
	r.m.mtp_send(0x0010_0000_000c_000b, 0)
	r.m.mtp_send(0x0088_0000_0000_0006, 0)
	r.run(5000)
	assert messages(r)[before..] == ['0:200000000c000c', '0:88000000000000', '0:50000100000002',
		'0:50000200000002', '0:50000300000002', '0:50000400000002', '0:50000800000002',
		'0:50000a00000002']
	assert !r.core.dead
}

fn test_the_darts_there_are() {
	for version in [u32(0x0100), 0x0201, 0x0202, 0x0203, 0x0204, 0x0300] {
		for streams in [u32(1), 16, 31, 32, 33, 64] {
			mut r := rig.new()
			r.m.dart.version = version
			r.m.dart.streams = streams
			r.core.board.dart_span = machine.dart_length
			r.m.dart.exceptions[0] = 0x8001
			r.m.dart.error = 0x8000_0011
			r.m.found(.asleep)
			assert r.core.start(), '${version:x} ${streams}: ${r.said()}'
			assert r.good()
			assert r.m.reachable() == 128
		}
	}
	for bits in [u32(32), 36, 37, 39, 40, 41, 42, 47] {
		mut r := rig.new()
		r.m.dart.address_bits = bits
		r.m.found(.asleep)
		assert r.core.start(), '${bits}: ${r.said()}'
		assert r.find(.translation).b == if bits > 36 { u64(4) } else { u64(3) }
		assert r.m.reachable() == 128
		assert r.good()
	}
	// One that has locked up over an error is unlocked first.
	mut r := rig.new()
	r.m.dart.diagnose = 2
	r.m.found(.asleep)
	assert r.core.start()
	assert r.m.dart.unlocked == 1
	assert r.good()
}

fn test_other_windows() {
	for start in [u64(0x4000), 0x8000_0000, 0x100_01ff_c000, 0x1ff_ffff_c000 - 0x200_0000,
		0xf_fe00_0000] {
		mut r := rig.new()
		r.core.board.dva = start
		r.m.mtp.wants = []
		r.m.found(.asleep)
		assert r.core.start(), '${start:x}: ${r.said()}'
		for at := u64(0); at < r.m.memory_length; at += 0x4000 {
			assert r.m.translate(0, start + at) == machine.memory_at + at
		}
		assert r.m.translate(0, start - 0x4000) == ~u64(0)
		assert r.m.translate(0, start + r.m.memory_length) == ~u64(0)
		assert r.good()
	}
	// One that wraps where the DART's addresses end, and one that needs more tables.
	mut r := rig.new()
	r.m.dart.address_bits = 36
	r.core.board.dva = 0xf_ffff_c000
	r.m.found(.asleep)
	assert !r.core.start()
	assert r.core.stop.what == 'a window the DART has not'
	assert r.good()
	r = rig.new()
	r.core.board.dva = 0xf_ffff_c000
	r.m.found(.asleep)
	assert !r.core.start()
	assert r.core.stop.what == 'no memory for the tables of the DART'
	assert r.good()
}

fn test_darts_that_will_not_do() {
	cases := {
		'the page size of the DART':              fn (mut r rig.Rig) { r.m.dart.page_bits = 12 }
		'no DART that is known':                  fn (mut r rig.Rig) { r.m.dart.address_bits = 31 }
		'no DART that is known ':                 fn (mut r rig.Rig) { r.m.dart.memory_bits = 0 }
		'no DART that is known  ':                fn (mut r rig.Rig) { r.m.dart.streams = 0 }
		'no DART that is known   ':               fn (mut r rig.Rig) { r.m.dart.memory_bits = 43 }
		'the registers of the DART end too soon': fn (mut r rig.Rig) {
			r.core.board.dart_span = 0x83c0
		}
		'memory the DART does not reach':         fn (mut r rig.Rig) { r.m.dart.memory_bits = 40 }
		'the DART is busy':                       fn (mut r rig.Rig) { r.m.dart.stuck = true }
		'the root of the stream':                 fn (mut r rig.Rig) {
			r.m.dart.ignores_root = true
		}
		'the control of the stream':              fn (mut r rig.Rig) {
			r.m.dart.ignores_control = true
		}
	}
	for what, break_it in cases {
		mut r := rig.new()
		break_it(mut r)
		r.m.found(.asleep)
		began := r.m.us()
		assert !r.core.start()
		assert r.core.stop.stage == .translation, '${what}: ${r.said()}'
		assert r.core.stop.what == what.trim_space(), r.said()
		assert r.m.mtp.runs == 0 && r.m.us() - began < 10000
		r.m.fails = r.m.fails.filter(what != 'the control of the stream')
		assert r.good(), what
	}
	// Nothing was written to one that was not what it should be.
	mut r := rig.new()
	r.m.dart.page_bits = 12
	r.m.found(.asleep)
	assert !r.core.start()
	assert r.m.trace.all(it.place == .filter)
}

fn test_a_locked_dart_is_left_alone() {
	mut r := rig.new()
	r.m.dart.locked = true
	r.m.mtp.wants = [machine.Want{1, 0x4000, machine.sram_at}]
	r.m.found(.asleep)
	assert r.core.start(), r.said()
	assert r.m.trace.all(it.place != .dart)
	assert r.find(.locked).a == 1 && r.count(.translation) == 0
	r.run(50000)
	assert r.core.stage == .running
	assert r.good()
	// There is no memory for it.
	r = rig.new()
	r.m.dart.locked = true
	r.m.found(.asleep)
	assert !r.core.start()
	assert r.count(.no_buffer) == 1 && r.core.stop.what == 'its power is not told'
	assert r.good()
}

fn test_filters() {
	// Locked: not written, as Linux has it.
	mut r := rig.new()
	r.m.dart.filter_locked = true
	r.m.found(.asleep)
	assert r.core.start(), r.said()
	assert r.m.trace.all(it.place != .filter)
	assert r.find(.filter).b == 9 && r.find(.filter).c == 1
	assert r.good()
	// One that does not read back.
	r = rig.new()
	r.m.dart.filter_deaf = true
	r.m.found(.asleep)
	assert r.core.start()
	assert r.find(.filter).a == 9 && r.find(.filter).b == 9 && r.find(.filter).c == 0
	assert r.good()
	// Lists that are none.
	for length in [0, 51, 53, 104 - 1, 17 * 52] {
		r = rig.new()
		list := []u8{len: if length == 0 { 1 } else { length }}
		r.core.board.filter_list = list.data
		r.core.board.filter_length = u32(length)
		r.m.found(.asleep)
		assert !r.core.start()
		assert r.core.stop.stage == .filter && r.core.stop.what == 'the list of the filter'
		assert r.m.trace.len == 0
		assert r.good()
	}
	r = rig.new()
	r.core.board.filter_span = 9 * 0x40 - 1
	assert !r.core.start() && r.m.trace.len == 0
	r = rig.new()
	r.core.board.filter_list = unsafe { nil }
	assert !r.core.start() && r.m.trace.len == 0
	// A range that ends before it begins, in the last entry: nothing is written.
	r = rig.new()
	mut list := r.m.list.clone()
	list[8 * 52 + 8] = 0
	r.core.board.filter_list = list.data
	assert !r.core.start()
	assert r.core.stop.what == 'the list of the filter' && r.m.trace.len == 0
	// Other values are written as they are.
	r = rig.new()
	for i in 0 .. 9 {
		r.m.list[i * 52 + 16] = u8(3 + i)
		r.m.list[i * 52 + 24] = u8(0x40 + i)
		r.m.list[i * 52 + 49] = u8(i)
		r.m.list[i * 52 + 50] = u8(15 - i)
	}
	r.m.found(.asleep)
	assert r.core.start(), r.said()
	assert r.m.dart.filter_control[5] == 0x5a && r.m.dart.kind[5] == 8 && r.m.dart.access[5] == 0x45
	assert r.good()
	// Sixteen entries are as many as there are.
	r = rig.new()
	mut long := r.m.list.clone()
	for long.len < 16 * 52 {
		long << r.m.list[0..52]
	}
	r.m.list = long
	r.core.board.filter_list = r.m.list.data
	r.core.board.filter_length = 16 * 52
	r.m.found(.asleep)
	assert r.core.start(), r.said()
	assert r.m.dart.filter_written == 16
	assert r.good()
}

// The tree's property: 16 bytes to a register, named by a word that reads backwards.
fn test_which_register_is_the_filter() {
	list := [u8(0x54), 0x52, 0x41, 0x44, 0, 0, 0, 0, 0x44, 0x41, 0x52, 0x54, 0, 0, 0, 0, 0x46,
		0x50, 0x41, 0x44, 0, 0, 0, 0, 0x44, 0x41, 0x50, 0x46, 0, 0, 0, 0, 0x46, 0x50, 0x41, 0x47,
		0, 0, 0, 0, 0x50, 0x53, 0x5f, 0x50, 0x52, 0x4f, 0x54, 0]
	assert mtpcore.filter_instance(list.data, 48) == 1
	assert mtpcore.filter_instance(list[16..].clone().data, 32) == 0
	assert mtpcore.filter_instance(list[32..].clone().data, 16) == -1
	assert mtpcore.filter_instance(list.data, 16) == -1
	assert mtpcore.filter_instance(list.data, 47) == -1
	assert mtpcore.filter_instance(list.data, 0) == -1
	assert mtpcore.filter_instance(unsafe { nil }, 48) == -1
}

fn test_plans_that_will_not_do() {
	changes := [
		fn (mut b mtpcore.Board) { b.asc = 0 },
		fn (mut b mtpcore.Board) { b.asc |= 1 },
		fn (mut b mtpcore.Board) { b.mailbox = 0 },
		fn (mut b mtpcore.Board) { b.dart = 0 },
		fn (mut b mtpcore.Board) { b.filter = 0 },
		fn (mut b mtpcore.Board) { b.fifo = 0 },
		fn (mut b mtpcore.Board) { b.interrupts = 0 },
		fn (mut b mtpcore.Board) { b.fifo_size = 0 },
		fn (mut b mtpcore.Board) { b.fifo_size = 0x20000 },
		fn (mut b mtpcore.Board) { b.fifo_size = 0x801 },
		fn (mut b mtpcore.Board) { b.free_mask = 0x7ff },
		fn (mut b mtpcore.Board) { b.buffer = unsafe { nil } },
		fn (mut b mtpcore.Board) { b.buffer_size-- },
		fn (mut b mtpcore.Board) { b.tables = unsafe { nil } },
		fn (mut b mtpcore.Board) { b.tables_address |= 0x1000 },
		fn (mut b mtpcore.Board) { b.tables_size = 0xc000 },
		fn (mut b mtpcore.Board) { b.memory = unsafe { nil } },
		fn (mut b mtpcore.Board) { b.memory_address |= 0x2000 },
		fn (mut b mtpcore.Board) { b.memory_size = 0 },
		fn (mut b mtpcore.Board) { b.memory_size = 0x2000000 },
		fn (mut b mtpcore.Board) { b.memory_size++ },
		fn (mut b mtpcore.Board) { b.dva = 0 },
		fn (mut b mtpcore.Board) { b.dva |= 0x1000 },
		fn (mut b mtpcore.Board) { b.dva_size = 0x1fc000 },
		fn (mut b mtpcore.Board) { b.sram = 0 },
		fn (mut b mtpcore.Board) { b.sram_size = 0 },
		fn (mut b mtpcore.Board) { b.sram_size = ~u64(0) },
	]
	for i, change in changes {
		mut r := rig.new()
		change(mut r.core.board)
		r.m.found(.asleep)
		assert !r.core.start(), '${i}'
		assert r.core.stop.stage == .board && r.core.stop.what == 'the plan', '${i}'
		assert r.m.trace.len == 0 && r.m.ns == 7_000_000_000
		assert r.poll() == 0
	}
	for stage in [mtpcore.Stage.none, .board, .filter, .translation, .processor, .hello, .power,
		.transport, .keyboard, .running, .crashed] {
		assert mtpcore.stage_name(stage).len != 0
	}
}
