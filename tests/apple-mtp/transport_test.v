// SPDX-License-Identifier: GPL-2.0-only
// Copyright (c) 2026 Alexander Medvednikov
//
// The FIFO, the frames in it and the HID transport over them, until a keyboard types.
module main

import apple.mtp.mtpcore
import machine
import rig

fn commands(r &rig.Rig) []string {
	return r.m.hid.commands.map('${it.face} ${it.flags:x} ${it.data.hex()}')
}

const whole = ['0 80 b403', '3 81 10', '0 80 b402']

fn test_the_order_is_linuxs() {
	mut r := rig.started()
	assert r.m.hid.commands.len == 0
	r.run(50000)
	assert r.good()
	assert commands(r) == whole
	assert r.m.hid.enabled_order == [u8(3), 2]
	assert r.core.stage == .running && r.core.stop.what == ''
	// What is told: the interfaces that are known of, and what STM says.
	assert r.count(.announced) == 3
	announced := r.told.filter(it.event == .announced)
	assert announced[0].a == 1 && announced[0].b == u64(int(mtpcore.Kind.multi_touch))
	assert announced[0].c == 110
	assert announced[1].a == 2 && announced[1].b == u64(int(mtpcore.Kind.keyboard))
	assert announced[1].c == u64(machine.keyboard_descriptor.len)
	assert announced[2].a == 3 && announced[2].b == u64(int(mtpcore.Kind.stm))
	assert r.find(.stm).a == 0x05ac && r.find(.stm).b == 0x0354 && r.find(.stm).c == 0x3412
	assert r.count(.enabled) == 1 && r.count(.ready) == 1 && r.count(.no_stm) == 0
	assert r.count(.not_ready) == 0 && r.count(.silence) == 0 && r.count(.stopped) == 0
	// Nothing more is ever said.
	r.run(10_000_000)
	assert commands(r) == whole
	assert r.good()
	// Frames are written by the word only.
	assert r.m.fifo.words == 3 * 6
}

fn test_the_bytes_of_a_command() {
	mut r := rig.started()
	r.run(50000)
	words := r.m.trace.filter(it.place == .fifo).map(it.value)
	// The header, the subheader, the command and its padding, the checksum.
	assert words[0] == 0x000c1108 && words[1] == 0x0000_0000 && words[2] == 0x00020080
		&& words[3] == 0 && words[4] == 0x000003b4 && words[5] == u64(~u32(0x000c1108 +
		0x00020080 + 0x000003b4)), words.str()
	assert words[6] == 0x000c1108 && words[7] == 0x00000300 && words[8] == 0x00010081
		&& words[10] == 0x10
	assert words[12] == 0x000c1108 && words[13] == 0x00000001 && words[16] == 0x000002b4
	assert r.m.trace.filter(it.place == .fifo).all(it.offset == 0x10 && it.width == 4)
}

fn test_numbers_are_the_firmwares() {
	for numbers in [[u8(0), 5, 1, 2, 3, 4], [u8(0), 2, 15, 14, 3, 1], [u8(0), 1, 3, 2, 5, 4]] {
		mut r := rig.started()
		for i in 0 .. 6 {
			r.m.hid.faces[i].number = numbers[i]
		}
		r.run(50000)
		assert r.good()
		assert r.m.hid.enabled_order == [numbers[3], numbers[2]]
		r.press(0, [u8(4)], false)
		r.poll()
		assert r.taken() == [u8(`a`)]
	}
	// In any order.
	mut r := rig.started()
	faces := r.m.hid.faces.clone()
	r.m.hid.faces = [faces[0], faces[3], faces[5], faces[2], faces[1], faces[4]]
	r.run(50000)
	assert r.good()
	assert commands(r) == whole
}

fn test_stm_is_never_ready() {
	mut r := rig.started()
	r.m.hid.stm_never = true
	r.run(1_990_000)
	assert commands(r) == whole[..1]
	assert r.count(.no_stm) == 0
	r.run(100_000)
	assert commands(r) == [whole[0], whole[2]]
	assert r.find(.no_stm).a == 3
	assert r.core.stage == .running
	assert r.good()
	r.press(2, [u8(4)], false)
	r.poll()
	assert r.taken() == [u8(`A`)]
	// Late is better than never, and is asked for its ID after all.
	r.m.later(0, .ready, 3, 0, 0)
	r.run(10000)
	assert commands(r) == [whole[0], whole[2], whole[1]]
	assert r.count(.stm) == 1
	assert r.good()
}

fn test_stm_is_never_announced() {
	mut r := rig.started()
	r.m.hid.stm_missing = true
	r.run(1_990_000)
	assert commands(r) == []
	r.run(100_000)
	assert commands(r) == [whole[2]]
	assert r.find(.no_stm).a == 3
	assert r.core.stage == .running
	assert r.good()
}

fn test_a_tree_without_stm() {
	for missing in [true, false] {
		mut r := rig.new()
		r.core.board.has_stm = false
		r.m.hid.stm_missing = missing
		r.m.found(.asleep)
		assert r.core.start(), r.said()
		r.run(50000)
		assert commands(r) == [whole[2]]
		assert r.core.stage == .running && r.count(.no_stm) == 0
		assert r.good()
	}
}

fn test_stm_fails_otherwise() {
	// Its enabling is refused: not waited for.
	mut r := rig.started()
	r.m.hid.stm_code = 0xe00002bc
	r.run(50000)
	assert commands(r) == [whole[0], whole[2]]
	assert r.find(.no_stm).a == 1 && r.find(.no_stm).b == 0xe00002bc
	assert r.core.stage == .running
	assert r.good()
	// Or not acknowledged: for a second.
	r = rig.started()
	r.m.hid.stm_mute = true
	r.m.hid.stm_never = true
	r.run(950_000)
	assert commands(r) == [whole[0]]
	r.run(100_000)
	assert commands(r) == [whole[0], whole[2]]
	assert r.find(.no_stm).a == 2
	assert r.good()
	// The ID is refused, not told, or too short: Linux goes on as well.
	r = rig.started()
	r.m.hid.id_code = 0xe00002c7
	r.run(50000)
	assert commands(r) == whole
	assert r.find(.no_stm).a == 1 && r.find(.no_stm).b == 0xe00002c7 && r.count(.stm) == 0
	assert r.core.stage == .running
	assert r.good()
	r = rig.started()
	r.m.hid.id_mute = true
	r.run(900_000)
	assert commands(r) == whole[..2]
	r.run(200_000)
	assert commands(r) == whole
	assert r.find(.no_stm).a == 2
	assert r.core.stage == .running
	assert r.good()
	for length in [0, 1, 10] {
		r = rig.started()
		r.m.hid.id = r.m.hid.id[..length].clone()
		r.run(50000)
		assert commands(r) == whole
		assert r.find(.no_stm).a == 4 && r.find(.no_stm).b == u64(length + 1)
		assert r.good()
	}
	// Longer than it has to be.
	r = rig.started()
	r.m.hid.id << []u8{len: 40, init: u8(`0` + index % 10)}
	r.run(50000)
	assert r.count(.stm) == 1 && commands(r) == whole
	assert r.good()
	// Ready before its enabling is acknowledged.
	r = rig.started()
	r.m.hid.ready_first = true
	r.run(50000)
	assert r.good()
	assert r.core.stage == .running
}

fn test_the_keyboard_is_refused() {
	mut r := rig.started()
	r.m.hid.keyboard_code = 0xe00002bc
	r.run(50000)
	assert r.core.stop.stage == .keyboard && r.core.stop.what == 'enabling it is refused'
	assert r.core.stop.value == 0xe00002bc
	assert r.count(.stopped) == 1 && !r.core.dead
	// Its reports are nobody's, as in Linux.
	r.press(0, [u8(4)], false)
	r.run(5000)
	assert r.taken() == []
	// The MTP is looked after all the same.
	r.m.ask_pin([u8(0xa0), 3, 13, 0, 3])
	r.m.mtp_notify(0x0050_0000_0000_0001, 2)
	r.run(5000)
	assert r.m.hid.pins_answered == 1 && r.m.mtp.owed_count == 0
	assert r.good()
	r = rig.started()
	r.m.hid.keyboard_mute = true
	r.m.hid.keyboard_never = true
	r.run(950_000)
	assert r.core.stop.what == ''
	r.run(150_000)
	assert r.core.stop.stage == .keyboard && r.core.stop.what == 'enabling it is not answered'
	assert r.good()
}

fn test_the_keyboard_is_not_ready() {
	mut r := rig.started()
	r.m.hid.keyboard_never = true
	r.run(1_900_000)
	assert r.count(.enabled) == 1 && r.count(.ready) == 0 && r.count(.not_ready) == 0
	r.press(0, [u8(5)], false)
	r.poll()
	assert r.taken() == [u8(`b`)]
	r.run(200_000)
	assert r.count(.not_ready) == 1
	r.run(3_000_000)
	assert r.count(.not_ready) == 1
	assert r.good()
}

fn test_reports_before_it_is_enabled_are_dropped() {
	mut r := rig.started()
	r.m.hid.keyboard_code = 1
	r.run(1000)
	for _ in 0 .. 20 {
		r.press(0, [u8(4)], false)
		r.run(1000)
	}
	assert r.taken() == []
	assert r.count(.typed) == 0
}

fn test_silence_is_told() {
	mut r := rig.started()
	r.m.hid.keyboard_missing = true
	r.run(4_900_000)
	assert r.count(.silence) == 0
	r.run(200_000)
	assert r.count(.silence) == 1
	note := r.find(.silence)
	assert note.a == u64(r.m.fifo.word_reads * 4 + r.m.fifo.byte_reads) && note.b != 0 && note.c == 0
	assert commands(r) == whole[..2]
	r.run(10_000_000)
	assert r.count(.silence) == 1
	assert r.good()
	// It may still come.
	r.m.announcement(2, 'keyboard', false, [])
	r.run(50000)
	assert commands(r) == whole
	assert r.core.stage == .running
	assert r.good()
}

// What is in the FIFO from before is read like everything else, not thrown away: the
// firmware announces its interfaces once.
fn test_what_is_in_the_fifo_already() {
	for noise in [0, 1, 7, 50] {
		mut r := rig.new()
		r.m.push_bytes(garbage(u32(noise), noise))
		r.m.announcement(2, 'keyboard', false, machine.block(0, machine.keyboard_descriptor))
		r.m.announcement(3, 'stm', false, [])
		r.m.hid.keyboard_missing = true
		r.m.hid.stm_missing = true
		r.m.found(.asleep)
		assert r.core.start(), r.said()
		r.run(50000)
		assert commands(r) == whole, '${noise}: ${r.said()}'
		assert r.core.stage == .running
		assert r.good()
	}
}

fn test_announcements_in_pieces() {
	for packets in [2, 3, 7] {
		mut r := rig.started()
		for mut f in r.m.hid.faces {
			f.packets = packets
		}
		r.run(50000)
		assert r.good()
		assert commands(r) == whole
		assert r.told.filter(it.event == .announced).map(it.c) == [u64(110),
			u64(machine.keyboard_descriptor.len), 51]
	}
}

// Alone with the transport: nothing is announced but what the test says.
fn alone() &rig.Rig {
	mut r := rig.new()
	r.m.hid.faces = r.m.hid.faces[..1].clone()
	r.core.board.has_stm = false
	r.m.found(.asleep)
	if !r.core.start() {
		panic(r.said())
	}
	r.run(5000)
	r.m.lenient = true
	return r
}

fn event(mut r rig.Rig, data []u8) {
	r.m.frame(0x12, 0, 0, 0, 0, data.data, u32(data.len))
	r.run(2000)
}

fn announce(number u8, name string, more u8, blocks []u8) []u8 {
	mut data := []u8{len: 22}
	data[0] = 0xf0
	data[3] = number
	for i, letter in name {
		data[4 + i] = letter
	}
	data[20] = more
	data << blocks
	return data
}

fn test_every_block_there_is() {
	descriptor := machine.block(0, []u8{len: 99})
	for blocks in [[]u8{}, descriptor, machine.block(7, 'name\x00'.bytes()), machine.block(7, []),
		machine.block(7, 'no end'.bytes()), machine.pin_block(1, 'afe-reset'),
		machine.block(1, []u8{len: 35}), machine.block(1, []u8{len: 400}), machine.block(2, []),
		machine.block(0xffff, []u8{len: 3}), machine.block(0x100, []), [u8(0)], [u8(0), 0, 4],
		[u8(0), 0, 5, 0, 1, 2, 3, 4], [u8(0), 0, 0xff, 0xff], [u8(2), 0, 0xff, 0xff, 1],
		[u8(1), 0, 36, 0]] {
		mut r := alone()
		event(mut r, announce(2, 'keyboard', 0, blocks))
		assert r.count(.announced) == 1, blocks.hex()
		assert r.find(.announced).c == if blocks == descriptor { u64(99) } else { u64(0) }
		assert commands(r) == whole[2..]
		assert r.good()
	}
	// What comes after the end is not looked at, and what came before it is.
	mut r := alone()
	mut blocks := machine.block(5, [u8(1)])
	blocks << descriptor
	blocks << machine.block(2, [])
	blocks << machine.block(0, []u8{len: 7})
	event(mut r, announce(2, 'keyboard', 0, blocks))
	assert r.find(.announced).c == 99
	assert r.good()
}

fn test_announcements_that_will_not_do() {
	for data in [announce(0, 'keyboard', 0, []), announce(16, 'keyboard', 0, []),
		announce(255, 'keyboard', 0, []), announce(2, 'keyboard', 1, []),
		announce(2, 'keyboards', 0, []), announce(2, 'keyboar', 0, []),
		announce(2, 'keyboardkeyboard', 0, []), announce(2, '', 0, []), announce(2, 'Keyboard', 0, []),
		announce(2, 'multi-touch', 0, []), announce(2, 'stm', 0, []), announce(2, 'comm', 0, []),
		announce(2, 'keyboard', 0, [])[..21].clone(), [u8(0xf0)], []u8{}, [u8(0xf1)], [u8(0xf1),
			2], [u8(0xf1), 0], [u8(0xf1), 16], [u8(0xf1), 255], [u8(0xa0)], [u8(0xa0), 2, 0, 0],
		[u8(0x55)], []u8{len: 300, init: 0xf0}] {
		mut r := alone()
		event(mut r, data)
		assert commands(r) == [], data.hex()
		assert !r.core.dead
		assert r.good()
		// The next one that will do is taken, unless its number is.
		event(mut r, announce(3, 'keyboard', 0, []))
		taken := data.len >= 22 && data[0] == 0xf0 && data[3] == 2 && data[20] == 1
		assert commands(r) == if taken { []string{} } else { ['0 80 b403'] }, data.hex()
		assert r.good()
	}
	// A second keyboard is none, and neither is one more of the same.
	mut r := alone()
	event(mut r, announce(2, 'keyboard', 0, []))
	event(mut r, announce(3, 'keyboard', 0, []))
	event(mut r, announce(2, 'keyboard', 0, []))
	event(mut r, announce(2, 'stm', 0, []))
	assert commands(r) == whole[2..]
	assert r.count(.announced) == 1
	// Sixteen letters are all there is of a name.
	r = alone()
	mut data := announce(4, 'multi-touch\x00\xff\xff\xff\xff', 0, [])
	event(mut r, data)
	assert r.find(.announced).a == 4 && commands(r) == []
	r.run(5_100_000)
	assert r.count(.silence) == 1
	assert r.good()
}

fn test_the_trackpad_is_left_alone() {
	mut r := rig.typing()
	// Whatever it says.
	touch := []u8{len: 800, init: u8(index)}
	r.m.report(1, touch)
	r.m.report(1, rig.keys(0, [u8(4)], false, false))
	r.m.report(4, rig.keys(0, [u8(4)], false, false))
	r.m.report(5, rig.keys(0, [u8(4)], false, false))
	r.m.report(3, rig.keys(0, [u8(4)], false, false))
	r.m.report(0, rig.keys(0, [u8(4)], false, false))
	r.m.report(15, rig.keys(0, [u8(4)], false, false))
	r.m.report(16, rig.keys(0, [u8(4)], false, false))
	r.m.report(255, rig.keys(0, [u8(4)], false, false))
	r.m.later(0, .ready, 1, 0, 0)
	r.run(10000)
	assert r.taken() == [] && r.count(.typed) == 0
	assert commands(r) == whole
	assert r.good()
}

fn test_pins() {
	mut r := rig.started()
	r.m.hid.pin_before_ready = true
	r.run(50000)
	assert r.good()
	assert commands(r) == ['0 80 b403', '0 80 a10df000e0a0030d0003', '3 81 10', '0 80 b402']
	assert r.find(.pin).a == 3 && r.find(.pin).b == 13 && r.find(.pin).c == 3
	// Of every length there is, for every interface, known or not.
	mut asked := 1
	for length in 5 .. 65 {
		mut data := []u8{len: length, init: u8(index * 7)}
		data[0] = 0xa0
		data[1] = u8(length)
		r.m.ask_pin(data)
		asked++
		r.run(3000)
		assert r.m.hid.pins_answered == asked, '${length}'
	}
	assert r.good()
	// Too short to be one: no answer, as in Linux.
	for length in 1 .. 5 {
		mut data := []u8{len: length}
		data[0] = 0xa0
		r.m.frame(0x12, 0, 0, 0, 0, data.data, u32(length))
		r.run(3000)
	}
	assert r.m.hid.pins_answered == asked
	assert r.good()
	assert r.count(.pin) == 8
	// Several at once are answered one by one.
	for i in 0 .. 8 {
		r.m.ask_pin([u8(0xa0), u8(i), 1, 2, 3])
	}
	r.run(20000)
	assert r.m.hid.pins_answered == asked + 8
	assert r.good()
	// More than are kept, and longer ones than are.
	for i in 0 .. 12 {
		r.m.ask_pin([u8(0xa0), u8(i), 1, 2, 3])
	}
	r.run(30000)
	assert r.m.hid.pins_answered == asked + 16
	r.m.hid.pins_count = 0
	mut long := []u8{len: 65}
	long[0] = 0xa0
	r.m.ask_pin(long)
	r.run(5000)
	assert r.m.hid.pins_answered == asked + 16 && r.m.hid.pins_count == 1
	r.m.hid.pins_count = 0
	r.press(0, [u8(6)], false)
	r.poll()
	assert r.taken() == [u8(`c`)]
	assert r.good()
}

fn test_a_pin_nobody_acknowledges() {
	mut r := rig.typing()
	r.m.hid.latency = 3_000_000
	r.m.ask_pin([u8(0xa0), 1, 1, 2, 3])
	r.m.ask_pin([u8(0xa0), 2, 1, 2, 3])
	r.run(900_000)
	assert r.m.hid.pins_answered == 1
	r.run(200_000)
	// Given up, and the next one sent with the next number.
	assert r.m.hid.pins_answered == 2
	assert r.good()
}

fn test_acknowledgements_have_to_match() {
	for wrong in 1 .. 64 {
		mut r := rig.started()
		r.m.hid.acknowledge_wrong = wrong
		r.run(50000)
		assert commands(r) == whole, '${wrong}'
		assert r.core.stage == .running && r.count(.no_stm) == 0 && r.count(.stm) == 1
		assert r.good()
	}
	// Late ones are none: the number is another by then.
	mut r := rig.started()
	r.m.hid.stm_mute = true
	r.m.hid.stm_never = true
	r.run(1_050_000)
	assert r.core.stage == .running
	// And one with nothing to acknowledge.
	for flags in [u8(0x80), 0x81, 0] {
		for number in 0 .. 4 {
			data := [u8(0xb4), 2]
			r.m.frame(0x11, u8(number), 0, flags, 0, data.data, 2)
		}
	}
	r.run(5000)
	assert commands(r) == [whole[0], whole[2]]
	assert r.good()
}

fn press_and_release(mut r rig.Rig, key u8) {
	r.press(0, [key], false)
	r.press(0, [], false)
}

fn test_split_frames() {
	// Byte by byte, and every other way to cut a stream of frames.
	for piece in [u32(1), 2, 3, 4, 5, 7, 8, 13, 29, 31, 32, 33, 47, 64, 100] {
		mut r := rig.typing()
		r.m.fifo.piece = piece
		r.m.fifo.piece_us = 300
		for key in 4 .. 30 {
			press_and_release(mut r, u8(key))
		}
		r.run(26 * 64 * 300 / u64(piece) + 20000)
		assert r.taken().bytestr() == 'abcdefghijklmnopqrstuvwxyz', '${piece}: ${r.said()}'
		assert r.good()
		if piece < 4 {
			assert r.m.fifo.byte_reads > 0
		}
	}
	// The start of it all, like that.
	mut r := rig.started()
	r.m.fifo.piece = 5
	r.m.fifo.piece_us = 700
	r.run(800_000)
	assert r.core.stage == .running, r.said()
	assert r.good()
}

fn test_a_full_fifo() {
	mut r := rig.typing()
	// More than it holds, and more than one call takes.
	for _ in 0 .. 10 {
		for key in 4 .. 30 {
			press_and_release(mut r, u8(key))
		}
	}
	for _ in 0 .. 260 {
		r.poll()
	}
	assert r.taken().bytestr() == 'abcdefghijklmnopqrstuvwxyz'.repeat(10)
	assert r.good()
	// What one call does is bounded: a FIFO, a mailbox, and what is sent.
	assert r.m.most < 2048 / 4 + 3 + 16 * 8 + 64, '${r.m.most}'
}

fn test_long_frames() {
	mut r := rig.typing()
	for length in [0, 1, 4, 2000, 2041, 2042, 5000, 0xfff0, 0xfff4] {
		r.m.report(1, []u8{len: length, init: u8(index)})
		press_and_release(mut r, 4)
		for _ in 0 .. 60 {
			r.poll()
		}
		assert r.taken() == [u8(`a`)], '${length}'
	}
	assert r.good()
	// The keyboard's own, with more in it than it needs.
	mut data := rig.keys(0, [u8(7)], false, false)
	data << []u8{len: 2000}
	r.m.report(2, data)
	r.poll()
	assert r.taken() == [u8(`d`)]
	assert r.good()
}

// Frames that are wrong in one way, each followed by one that is right.
fn test_wrong_frames() {
	// Where, and which bits.
	ways := [[u32(0), 0x0f], [u32(0), 0x01], [u32(2), 0x07], [u32(2), 0x04], [u32(3), 0x01],
		[u32(31), 0x80], [u32(19), 0x01], [u32(5), 0x11], [u32(4), 0x01], [u32(12), 0x10],
		[u32(1), 0x32], [u32(6), 0x04]]
	for how in ways {
		mut r := rig.typing()
		assert r.m.fifo.count == 0
		r.press(0, [u8(4)], false)
		r.m.spoil(how[0], u8(how[1]))
		press_and_release(mut r, 5)
		press_and_release(mut r, 6)
		r.run(2_500_000)
		assert r.taken().bytestr() == 'bc', '${how}: ${r.said()}'
		assert !r.core.dead
		assert r.good()
	}
}

fn test_a_sub_header_that_does_not_fit() {
	mut r := rig.typing()
	for how in 0 .. 5 {
		mut body := []u8{len: 32}
		body[0] = 8
		body[1] = 0x12
		body[2] = 20
		body[5] = 2
		match how {
			0 { machine.put16(mut body, 10, 13) }
			1 { machine.put16(mut body, 10, 0xffff) }
			2 { body[2] = 4 }
			3 { body[2] = 0 }
			else { body[8] = 0x80 }
		}
		body[16] = 1
		body[19] = 4
		length := int(body[2]) + 12
		mut sum := u32(0)
		for i := 0; i < length - 4; i += 4 {
			sum += machine.word32(body.data, u64(i))
		}
		sum = ~sum
		for i in 0 .. 4 {
			body[length - 4 + i] = u8(sum >> (8 * i))
		}
		r.m.push_bytes(body[..length].clone())
		press_and_release(mut r, 8)
		r.poll()
		assert r.taken() == [u8(`e`)], '${how}'
	}
	assert r.good()
}

// A length that is no whole number of words is none, whatever its sum: 21 bytes, and the
// checksum where rounding the length up would have it.
fn test_a_length_that_is_not_aligned() {
	for length in [21, 22, 23] {
		mut r := rig.typing()
		mut body := []u8{len: 36}
		body[0] = 8
		body[1] = 0x12
		body[2] = u8(length)
		body[5] = 2
		body[10] = 10
		body[16] = 1
		body[19] = 4
		mut sum := u32(0)
		for i := 0; i < 32; i += 4 {
			sum += machine.word32(body.data, u64(i))
		}
		for i in 0 .. 4 {
			body[32 + i] = u8(~sum >> (8 * i))
		}
		r.m.push_bytes(body)
		press_and_release(mut r, 5)
		r.run(2_500_000)
		assert r.taken() == [u8(`b`)]
		assert r.good()
	}
}

fn test_channels() {
	// A channel that is not known is taken for reports, as in Linux.
	mut r := rig.typing()
	data := rig.keys(0, [u8(4)], false, false)
	r.m.frame(0x44, 0, 2, 0, 0, data.data, 10)
	r.poll()
	assert r.taken() == [u8(`a`)]
	none_ := rig.keys(0, [], false, false)
	r.m.frame(0x12, 0, 2, 0, 0, none_.data, 10)
	// Other groups are none of ours.
	for flags in [u8(0x40), 0x80, 0xc0, 0x81] {
		r.m.frame(0x12, 0, 2, flags, 0, data.data, 10)
	}
	r.poll()
	assert r.taken() == []
	// The other six bits do not matter.
	r.m.frame(0x12, 0, 2, 0x3f, 0, data.data, 10)
	r.poll()
	assert r.taken() == [u8(`a`)]
	assert r.good()
}

fn garbage(seed u32, length int) []u8 {
	mut state := seed
	mut data := []u8{len: length}
	for i in 0 .. length {
		state = state * 1664525 + 1013904223
		data[i] = u8(state >> 23)
	}
	return data
}

fn test_garbage_between_frames() {
	for seed in u32(1) .. 60 {
		mut r := rig.typing()
		press_and_release(mut r, 4)
		r.m.push_bytes(garbage(seed, int(seed) * 7 % 203 + 1))
		press_and_release(mut r, 5)
		r.m.push_bytes(garbage(seed + 1000, int(seed) % 9))
		press_and_release(mut r, 6)
		r.run(2_500_000)
		assert r.taken().bytestr() == 'abc', '${seed}: ${r.said()}'
		assert !r.core.dead
		assert r.good()
	}
	// Something that begins like a frame, longer than all that follows.
	for length in [u8(0x20), 0xf0] {
		mut r := rig.typing()
		r.m.push_bytes([u8(8), 0x12, 0, length, 1, 2, 0, 0])
		press_and_release(mut r, 4)
		press_and_release(mut r, 5)
		r.run(900_000)
		assert r.taken() == []
		r.run(300_000)
		// It took a second, and nothing is lost.
		assert r.taken().bytestr() == 'ab'
		press_and_release(mut r, 6)
		r.poll()
		assert r.taken().bytestr() == 'c'
		assert r.good()
	}
	// Or short, and all of it there: it hides nothing that it seems to contain.
	for length in [u8(0), 4, 8, 20, 24, 28, 32, 60, 100] {
		mut r := rig.typing()
		r.m.push_bytes([u8(8), 0x12, length, 0, 1, 2, 0, 0])
		for key in 4 .. 10 {
			press_and_release(mut r, u8(key))
		}
		for _ in 0 .. 4 {
			r.poll()
		}
		assert r.taken().bytestr() == 'abcdef', '${length}'
		assert r.good()
	}
	// While others keep coming it is two.
	mut r := rig.typing()
	r.m.push_bytes([u8(8), 0x12, 0, 0xf0, 1, 2, 0, 0])
	mut typed := ''
	for i in 0 .. 24 {
		press_and_release(mut r, u8(4 + i))
		r.run(100_000)
		typed += r.taken().bytestr()
		assert typed.len == if i < 19 { 0 } else { typed.len }
	}
	assert typed == 'abcdefghijklmnopqrstuvwx', typed
	assert r.good()
	// The same after something is known to be wrong: what can be one is fewer.
	r = rig.typing()
	r.m.push_bytes([u8(3), 8, 0x12, 0, 0xf0, 1, 2, 0, 0, 8, 0x13, 4, 0, 1, 2, 0, 0, 8, 0x12, 4,
		0, 1, 16, 0, 0])
	press_and_release(mut r, 7)
	r.poll()
	assert r.taken().bytestr() == 'd'
	// One that is begun and never ended.
	for length in 1 .. 31 {
		r = rig.typing()
		r.press(0, [u8(4)], false)
		r.m.fifo.count -= 32 - u32(length)
		r.m.fifo.arrived = r.m.fifo.count
		r.run(1_100_000)
		assert r.taken() == []
		press_and_release(mut r, 5)
		r.poll()
		assert r.taken() == [u8(`b`)], '${length}'
		assert r.good()
	}
}

fn test_a_key_whose_release_is_lost_does_not_repeat() {
	mut r := rig.typing()
	r.press(0, [u8(4)], false)
	r.run(600_000)
	assert r.taken().len >= 3
	// A frame that is spoilt on the way.
	r.press(0, [], false)
	r.m.spoil(20, 1)
	r.run(3_000_000)
	assert r.taken().len <= 1
	assert r.good()
}

fn test_nothing_but_garbage() {
	mut r := rig.typing()
	r.press(0, [u8(4)], false)
	r.poll()
	assert r.taken() == [u8(`a`)]
	r.mode = 2
	for i in 0 .. 70 {
		r.m.push_bytes([]u8{len: 4096, init: u8(0x99)})
		r.run(10000)
		if r.core.dead {
			break
		}
		assert i < 68
	}
	assert r.core.dead
	assert r.core.stop.what == 'the FIFO holds no frames'
	assert r.core.stop.address == machine.data_at + 0x2c && r.core.stop.value == 0x40000
	// The key is let go of, once.
	assert r.taken().bytestr() == '\x1b[?4;0h'
	trace := r.m.trace.len
	taken := r.m.fifo.word_reads
	r.run(1_000_000)
	assert r.m.trace.len == trace && r.m.fifo.word_reads == taken && r.taken() == []
	assert r.count(.stopped) == 1
	assert r.good()
}

// What begins like a frame at every place and is none, each of it long: one call sums up
// only so much.
fn test_one_call_does_so_much() {
	mut r := rig.typing()
	mut noise := []u8{}
	for _ in 0 .. 512 {
		noise << [u8(8), 0x12, 0, 0x10, 0, 2, 0, 0]
	}
	mut most := u64(0)
	for _ in 0 .. 60 {
		r.m.push_bytes(noise)
		for _ in 0 .. 2 {
			before := r.core.condition().dropped
			r.poll()
			now := r.core.condition().dropped - before
			if now > most {
				most = now
			}
		}
	}
	assert most > 100 && most < 400, '${most}'
	assert !r.core.dead
	assert r.good()
}

fn test_counts_that_are_nonsense() {
	for value in [u32(0xffffffff), 0x10000, 0x80000000] {
		mut r := rig.typing()
		r.press(0, [u8(4)], false)
		r.poll()
		r.m.fifo.count_lies = true
		r.m.fifo.count_lie = value
		r.run(900_000)
		assert !r.core.dead
		// For a moment it may be.
		r.m.fifo.count_lies = false
		r.run(10_000)
		r.m.fifo.count_lies = true
		r.run(900_000)
		assert !r.core.dead
		r.run(200_000)
		assert r.core.dead
		assert r.core.stop.what == 'the FIFO answers with nonsense'
		assert r.core.stop.address == machine.data_at + 0x2c && r.core.stop.value == value
		assert r.good()
	}
	// More than it can hold, but not nonsense: as much as it can.
	mut r := rig.typing()
	press_and_release(mut r, 4)
	r.m.fifo.count_lies = true
	r.m.fifo.count_lie = 0xffff
	r.m.most = 0
	r.poll()
	assert r.m.most < 512 + 64
	assert r.taken().len == 1
}

fn test_room_that_never_comes() {
	// From the start: STM is not waited for for ever, and neither is the keyboard.
	mut r := rig.started()
	r.m.fifo.closed = true
	r.run(950_000)
	assert r.m.fifo.words == 0 && r.count(.no_stm) == 0
	r.run(100_000)
	assert r.find(.no_stm).a == 2
	r.run(1_000_000)
	assert r.core.stop.stage == .keyboard && r.core.stop.what == 'the FIFO takes no frame'
	assert !r.core.dead
	assert r.m.fifo.words == 0
	assert r.good()
	// Not room enough for a whole frame is none.
	r = rig.started()
	r.m.fifo.free_lies = true
	r.m.fifo.free_lie = 23
	r.run(500_000)
	assert r.m.fifo.words == 0
	r.m.fifo.free_lie = 24
	r.run(50_000)
	assert r.core.stage == .running
	assert r.good()
	// Nonsense is none either.
	r = rig.started()
	r.core.board.free_mask = 0xffffffff
	r.m.fifo.free_lies = true
	r.m.fifo.free_lie = 0xffffffff
	r.run(100_000)
	assert r.m.fifo.words == 0
	assert r.good()
	// So does one of another interface.
	r = rig.started()
	r.m.hid.stm_never = true
	r.run(20_000)
	r.m.fifo.closed = true
	r.m.ask_pin([u8(0xa0), 3, 13, 0, 3])
	r.run(5_000)
	r.m.later(0, .ready, 3, 0, 0)
	r.run(5_000)
	r.m.fifo.closed = false
	r.run(50_000)
	assert commands(r) == [whole[0], '0 80 a10df000e0a0030d0003', whole[1], whole[2]]
	assert r.good()
	// A frame that waits keeps the next one waiting.
	r = rig.typing()
	r.m.fifo.closed = true
	for i in 0 .. 3 {
		r.m.ask_pin([u8(0xa0), u8(i), 1, 2, 3])
	}
	r.run(100_000)
	r.m.fifo.closed = false
	r.run(100_000)
	assert r.m.hid.pins_answered == 3
	assert r.good()
}

fn test_the_buffer_is_emptied_whenever_there_is_something() {
	// For as long as it takes to go round the buffer many times, frames of every length.
	mut r := rig.typing()
	mut expected := ''
	for i in 0 .. 400 {
		r.m.report(1, []u8{len: (i * 37) % 1500, init: u8(index + i)})
		key := u8(4 + i % 26)
		press_and_release(mut r, key)
		expected += u8(`a` + i % 26).ascii_str()
		r.poll()
	}
	r.run(400_000)
	assert r.taken().bytestr() == expected
	assert !r.core.dead
	assert r.good()
}
