// SPDX-License-Identifier: GPL-2.0-only
// Copyright (c) 2026 Alexander Medvednikov
//
// From the boot ROM to a radio that takes commands, and every way that can end early.
module main

import apple.n1.radio
import chip
import os
import rig

fn test_boot_reaches_the_radio() {
	mut t := rig.new()
	assert t.radio.state() == 1
	assert t.status(0) == 1 && t.status(160) == 0
	assert t.radio.poll() == 0 && t.radio.scan() == -1
	assert t.boot() == 0
	assert t.good()
	assert t.radio.state() == 3
	assert t.radio.boot_stage() == 19
	// Once each.
	c := t.chip
	assert c.cycles == 1 && c.enumerated == 1
	assert c.mastered[0] && c.mastered[1] && c.mastered[2]
	assert c.messages_seen == 4 && c.hello_seen
	assert c.opened.len == 12
	assert c.commands == [u32(0), 1, 2, 19, 8, 7]
	assert c.started && c.interface && c.awake == 0
	// No interrupt was asked for.
	assert 0x50 !in c.config[0] && 0x50 !in c.config[1] && 0x50 !in c.config[2]
	status := t.status_bytes()
	assert chip.le(status, 0, 4) == 3 && chip.le(status, 4, 4) == 0
	assert chip.le(status, 8, 4) == 0x1901
	assert status[32..38] == c.mac && status[38] == 0
	assert chip.le(status, 160, 4) == 1 && chip.le(status, 164, 4) == 0
	assert chip.le(status, 168, 4) == 0 && chip.le(status, 172, 4) == 0
	assert status[40..42].bytestr() == 'N1' && status[42] == 0
	assert status[120..134].bytestr() == 'apple,centauri' && status[134] == 0
	// 13 + 8 + 12 + 5 channels, and 24 of 6 GHz.
	assert chip.le(status, 212, 4) == 62
	// The buffers of the received frames are all there, less the one that tells a full
	// ring from an empty one.
	assert t.chip.buffers() == 2047
	// What completes on the first rings is acknowledged.
	t.chip.event(0, 0x80000030, 0)
	t.run(5000)
	for ring in 0 .. 5 {
		assert t.chip.index(2, ring) == t.chip.index(0, ring)
	}
	assert t.chip.index(2, 0) == 12 && t.chip.index(2, 3) != 0
	// The second time is no time.
	before := t.chip.mmio_writes
	assert t.boot() == -2
	assert t.chip.mmio_writes == before
	assert t.good()
	t.free()
}

fn test_the_loader_may_need_no_new_link() {
	mut t := rig.new()
	// It waits for the link to be taken down, and then no longer does.
	t.chip.skip_loader = true
	assert t.boot() == 0
	assert t.good()
	assert t.chip.cycles == 0
	t.free()
}

fn test_message_pages() {
	mut t := rig.new()
	t.radio.message_pages = true
	assert t.boot() == 0
	assert t.good()
	for function in 0 .. 3 {
		config := t.chip.config[function].clone()
		// Enabled, 32 vectors, and 64 bits as it was.
		assert config[0x50] == 0x00db0005, config[0x50].hex()
		address := u64(config[0x54]) | u64(config[0x58]) << 32
		assert config[0x5c] == 0xa5a0 + 0x100 * u32(function)
		assert t.chip.bytes(function, address, 0x4000).all(it == 0)
	}
	t.free()
}

fn test_every_function_is_waited_for() {
	for delay in [u64(1), 20000, 400000] {
		mut t := rig.new()
		t.chip.delay = delay
		assert t.boot() == 0
		assert t.good()
		t.free()
	}
}

fn refused(image []u8) {
	mut t := rig.new()
	before := t.chip.mmio_reads + t.chip.mmio_writes
	assert t.radio.boot(image.data, u64(image.len), t.chip.platform) == -1
	assert t.chip.mmio_reads + t.chip.mmio_writes == before
	assert t.chip.allocations == 0
	// Another image may follow.
	assert t.radio.state() == 1
	assert t.boot() == 0
	assert t.good()
	t.free()
}

fn test_images_that_are_not() {
	good := chip.new().image
	refused(good[..0x2f])
	refused([]u8{})
	mut image := good.clone()
	image[0x20] = `x`
	refused(image)
	image = good.clone()
	image[0x27] = `x`
	refused(image)
	// No ticket, as in the files of macOS.
	image = good.clone()
	chip.set(mut image, 0x10, 4, 0)
	refused(image)
	image = good.clone()
	chip.set(mut image, 0x14, 4, 0)
	refused(image)
	// One that is not all there.
	refused(good[..good.len - 1])
	image = good.clone()
	chip.set(mut image, 0x14, 4, 0xffffffff)
	refused(image)
	// Tables.
	for count in [u64(0), 257, 0xffffffff] {
		image = good.clone()
		chip.set(mut image, 0x28, 4, count)
		refused(image)
	}
	c := chip.new()
	at, length := c.second()
	for count in [u64(0), 4, 6, 257] {
		image = good.clone()
		chip.set(mut image, at + 0x28, 4, count)
		refused(image)
	}
	image = good.clone()
	image[at + 0x24] = `x`
	refused(image)
	image = good.clone()
	chip.set(mut image, at + 0x34, 4, 0x4000000)
	refused(image)
	image = good.clone()
	chip.set(mut image, at + 0x34, 4, 0xfffffff0)
	refused(image)
	for i in 0 .. 4 {
		if good[0x30 + 16 * i..0x34 + 16 * i].bytestr() != '2ftb' {
			continue
		}
		for bad in [u64(0), 0x2f, 0xffffffff, u64(good.len - length + 1)] {
			image = good.clone()
			chip.set(mut image, 0x34 + 16 * i, 4, bad)
			refused(image)
		}
		for bad in [u64(0), 0x2f, 0xffffffff] {
			image = good.clone()
			chip.set(mut image, 0x38 + 16 * i, 4, bad)
			refused(image)
		}
		image = good.clone()
		image[0x30 + 16 * i] = `x`
		refused(image)
	}
}

// N1_IMAGE may name an image of Apple's, which is not in the repository: that of macOS,
// Centauri/ftab.bin, or one with a ticket.
fn test_an_image_of_apples() {
	path := os.getenv('N1_IMAGE')
	if path == '' {
		return
	}
	mut t := rig.new()
	t.chip.take_image(os.read_bytes(path) or { panic(err) })
	assert t.boot() == 0
	assert t.good()
	println('${t.chip.image.len} bytes, which need ${t.chip.needs}')
	t.free()
}

fn test_addresses_that_are_not() {
	for mac in [[u8(1), 2, 3, 4, 5, 6], []u8{len: 6}] {
		mut c := chip.new()
		mut r := radio.new(c.bus(), mac.data)
		assert r.boot(c.image.data, u64(c.image.len), c.platform) == -1
		assert c.mmio_writes == 0
		c.free()
	}
}

// A boot that ends early: with what result, at which stage, and in how long at most.
fn ends(mut t rig.Rig, result int, stage u32, seconds u64) {
	begin := t.chip.time
	got := t.boot()
	assert got == result, 'result ${got} at stage ${t.radio.boot_stage()}'
	assert t.radio.boot_stage() == stage, 'stage ${t.radio.boot_stage()}'
	assert t.chip.time - begin <= seconds * 1000000, 'took ${t.chip.time - begin}'
	assert t.radio.state() == 6
	assert t.status(0) == 6 && int(i32(t.status(4))) == result && t.status(160) == 0
	assert t.status(176) == stage
	if !t.good() {
		assert false
	}
	// That was all.
	reads := t.chip.mmio_reads
	writes := t.chip.mmio_writes
	assert t.boot() == -2
	assert t.radio.scan() == -1 && t.join('net', 'password') == -1 && t.switch_radio(0) == -1
	assert t.radio.poll() == 0
	assert t.send(rig.frame([]u8{len: 6, init: 0xff}, t.chip.mac, 60, 1)) == -7
	assert t.chip.mmio_reads == reads && t.chip.mmio_writes == writes
	t.radio.stop()
	assert !t.chip.mastered[0] && !t.chip.mastered[1] && !t.chip.mastered[2]
	t.free()
}

fn test_another_chip() {
	for id in [u32(0x1901106c), 0x1902106b, 0xffffffff] {
		mut t := rig.new()
		t.chip.id_control = id
		ends(mut t, -6, 1, 1)
	}
	mut other := rig.new()
	other.chip.id_control = 0x1900106b
	assert other.boot() == 0
	assert other.status(8) == 0x1900
	other.free()
}

fn test_a_chip_that_runs_already() {
	for stage in [u32(1), 2, 3, 4, 0xffffffff] {
		mut t := rig.new()
		t.chip.first_stage = stage
		ends(mut t, -3, 1, 1)
		assert t.chip.mmio_writes == 0
	}
}

fn test_rom() {
	mut t := rig.new()
	t.chip.image_response = 2
	ends(mut t, -3, 3, 2)
	t = rig.new()
	t.chip.image_response = 0xffffffff
	ends(mut t, -3, 3, 2)
	t = rig.new()
	t.chip.mute_at = .image_answer
	ends(mut t, -4, 3, 21)
	t = rig.new()
	t.chip.mute_at = .loader_waits
	ends(mut t, -4, 4, 22)
	for stage in [u32(1), 2, 3, 5, 0xffffffff] {
		t = rig.new()
		t.chip.loader_stage = stage
		ends(mut t, -3, 4, 2)
	}
}

fn test_link() {
	mut t := rig.new()
	t.chip.cycle_result = -5
	ends(mut t, -3, 5, 2)
	t = rig.new()
	t.chip.master_stuck[0] = true
	// What is outstanding does not end: the link stays up, and stop() cannot help it.
	assert t.boot() == -3
	assert t.radio.boot_stage() == 5 && t.chip.cycles == 0
	t.free()
	for stage in [u32(3), 0xffffffff] {
		t = rig.new()
		t.chip.stage_after = stage
		ends(mut t, -3, 6, 3)
	}
	for stage in [u32(0), 4] {
		t = rig.new()
		t.chip.stage_after = stage
		ends(mut t, -4, 6, 4)
	}
}

fn test_functions() {
	mut t := rig.new()
	t.chip.enumerate_result = 7
	ends(mut t, -3, 7, 3)
	t = rig.new()
	t.chip.id_alpha = 0x1903106b
	ends(mut t, -6, 7, 3)
	t = rig.new()
	t.chip.id_beta = 0xffffffff
	ends(mut t, -6, 7, 3)
	for function in 0 .. 3 {
		t = rig.new()
		t.chip.master_refused[function] = true
		ends(mut t, -3, if function == 0 { u32(3) } else { u32(7) }, 3)
	}
}

fn test_memory() {
	// Every piece of it, not given or not where the chip could reach it.
	mut t := rig.booted()
	count := t.chip.allocations
	t.free()
	// The image, its descriptor, the firmware's memory, Control's context of two, three
	// parts of the former, Control's rings, the window, Alpha's context.
	assert count == 14
	for i in 1 .. count + 1 {
		t = rig.new()
		t.chip.refuse_memory = i
		assert t.boot() == -2, 'allocation ${i}'
		assert t.radio.state() == 6 && t.chip.fails.len == 0
		t.free()
		t = rig.new()
		t.chip.odd_memory = i
		assert t.boot() == -2, 'allocation ${i}'
		assert t.radio.state() == 6 && t.chip.fails.len == 0
		t.free()
	}
}

fn test_control() {
	mut t := rig.new()
	t.chip.control_stage_ok = 3
	ends(mut t, -3, 9, 4)
	t = rig.new()
	t.chip.control_stage_ok = 0xffffffff
	ends(mut t, -3, 9, 4)
	t = rig.new()
	t.chip.mute_at = .control_runs
	ends(mut t, -4, 9, 5)
	t = rig.new()
	t.chip.mute_at = .control_greets
	ends(mut t, -4, 10, 5)
	t = rig.new()
	t.chip.mute_at = .control_ready
	ends(mut t, -4, 10, 5)
	// What the firmware wrote over its table.
	t = rig.new()
	t.chip.spoil_table = true
	ends(mut t, -5, 11, 4)
	t = rig.new()
	t.chip.mute_at = .control_messages
	ends(mut t, -4, 12, 5)
	t = rig.new()
	t.chip.mute_at = .hello
	ends(mut t, -4, 12, 6)
	t = rig.new()
	t.chip.hello_code = 0x100
	ends(mut t, -5, 12, 4)
	t = rig.new()
	t.chip.hello_code = 1
	ends(mut t, -5, 12, 4)
	t = rig.new()
	t.chip.hello_length = 7
	ends(mut t, -5, 12, 4)
}

fn test_alpha() {
	mut t := rig.new()
	t.chip.alpha_stage_ok = 3
	ends(mut t, -3, 13, 5)
	t = rig.new()
	t.chip.mute_at = .alpha_runs
	ends(mut t, -4, 13, 6)
	t = rig.new()
	t.chip.mute_at = .alpha_greets
	ends(mut t, -4, 14, 6)
	t = rig.new()
	t.chip.mute_at = .alpha_ready
	ends(mut t, -4, 14, 6)
	t = rig.new()
	t.chip.mute_at = .alpha_messages
	ends(mut t, -4, 15, 7)
	t = rig.new()
	t.chip.mute_at = .commands
	ends(mut t, -4, 16, 8)
	t = rig.new()
	t.chip.mute_at = .packet
	ends(mut t, -4, 16, 8)
}

fn test_commands_of_the_start() {
	for id in [u32(0), 1, 2] {
		mut t := rig.new()
		t.chip.refuse[id] = 313
		assert t.boot() == -3
		assert t.radio.boot_stage() == 16 && t.radio.state() == 6
		assert t.radio.failed_command() == id && t.radio.failed_status() == 313
		assert t.status(196) == id && t.status(200) == 313
		t.free()
		t = rig.new()
		t.chip.silent[id] = true
		ends(mut t, -4, 16, 8)
	}
	// The firmware may keep to itself what it can do, and not save power.
	for id in [u32(8), 19, 7] {
		mut t := rig.new()
		t.chip.refuse[id] = 334
		assert t.boot() == 0
		assert t.good()
		t.free()
		t = rig.new()
		t.chip.silent[id] = true
		ends(mut t, -4, if id == 7 { u32(18) } else { u32(17) }, 10)
	}
}

fn test_answers_on_either_ring() {
	mut t := rig.new()
	t.chip.reply_ring = 3
	assert t.boot() == 0
	assert t.good()
	t.free()
}

fn test_a_crash_at_any_time() {
	mut whole := rig.new()
	begin := whole.chip.time
	assert whole.boot() == 0
	took := whole.chip.time - begin
	whole.free()
	mut crashed := 0
	for at := u64(0); at < took; at += took / 97 {
		mut t := rig.new()
		t.chip.crash(at)
		result := t.boot()
		// Before Alpha is started the crash is undone by its start.
		if result != 0 {
			crashed++
			assert result == -3 || result == -4, '${result}'
			assert t.radio.state() == 6
		}
		t.free()
	}
	assert crashed > 10
}

fn test_a_clock_that_stands_still() {
	mut t := rig.new()
	t.chip.frozen = true
	assert t.boot() == -4
	assert t.radio.boot_stage() == 3
	assert t.chip.turns < 10000
	t.free()
	// Later, in a command.
	t = rig.booted()
	t.chip.frozen = true
	assert t.switch_radio(0) == -4
	assert t.radio.state() == 6
	t.free()
	// And in those that are waited for elsewhere.
	t = rig.booted()
	t.chip.aps << chip.wpa2('Net', 'password', 1, 1, 36)
	assert t.radio.scan() == 0
	assert t.wait_scan(20000000)
	t.chip.frozen = true
	t.chip.silent[0x20000] = true
	assert t.join('Net', 'password') == -4
	assert t.radio.state() == 6
	t.free()
	t = rig.booted()
	t.chip.frozen = true
	assert t.radio.scan() == -4
	assert t.radio.state() == 6
	t.free()
}

fn test_stop_at_once() {
	mut t := rig.new()
	t.radio.stop()
	assert t.radio.state() == 6
	assert t.boot() == -2
	assert t.chip.mmio_reads + t.chip.mmio_writes == 0
	t.radio.stop()
	t.free()
}
