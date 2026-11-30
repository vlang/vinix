// SPDX-License-Identifier: GPL-2.0-only
// Copyright (c) 2026 Alexander Medvednikov
//
// The link taken down and trained anew while the N1's firmware runs, and what follows.
module port

fn test_cycle_every_write_is_the_references() {
	mut m := mastering_model()
	ok := m.port.cycle()
	assert ok, m.told()
	assert m.violations == [], m.told()
	difference := differs(m.trace, want_cycle())
	assert difference == '', difference
	assert m.cycles == 1
	assert m.port.ready && m.port.stage == .done
	assert m.port.link_speed == 3 && m.port.link_width == 1
	assert m.port.function[0].identity == 0x1901106b
}

fn test_control_answers_as_before() {
	mut m := running_model(true, false)
	base := function_base(0)
	assert m.regs[base + 4] & 0xffff == 0x406
	assert m.regs[base + 0x10] == 0x8400000c
	assert m.regs[base + 0x20] == 0x8200000c
	assert m.regs[base + 0x44] & 3 == 0
	assert m.regs[mw_ecam + 0x18] & 0xffffff == 0x010100
	assert m.regs[mw_ecam + 0x04] & 0xffff == 0x406
	assert m.regs[mw_port + 0x3004] == 0x80010100
	assert m.regs[mw_port + 0x3008] == 0
	assert m.translates(1) && !m.translates(2)
	assert m.port.config_read32(0, 0) == 0x1901106b
	m.regs[mw_bar + 0x8000] = 1
	assert m.port.register_read32(0, 0x8000) == 1
	// And the interrupts are still off.
	assert m.regs[mw_port + 0x124] & 1 == 0 && m.regs[mw_port + 0x104] == 0xffffffff
	assert m.violations == [], m.told()
}

fn test_one_that_may_not_reach_memory_does_not_after_it_either() {
	mut m := new_model()
	assert m.port.open()
	m.trace.clear()
	assert m.port.cycle(), m.told()
	assert m.violations == [], m.told()
	assert m.regs[function_base(0) + 4] & 0xffff == 0x402
	assert m.trace.filter(it.place == .endpoint && it.offset == 4 && it.value & 4 != 0).len == 0
}

// The endpoint is asked whether it has ended what it had begun, with patience.
fn test_the_endpoint_drains_first() {
	for polls in 0 .. 5 {
		mut m := mastering_model()
		m.pending[0] = polls
		start := m.clock
		ok := m.port.cycle()
		if polls < 4 {
			assert ok, m.told()
			assert m.clock - start > [u64(0), 100_000, 300_000, 700_000][polls]
		} else {
			assert !ok
			assert m.port.stop.stage == .quiesce
			assert m.trace.filter(it.place == .endpoint && it.offset == 0x44).len == 0
			assert m.trace.filter(it.place in [.port, .perst, .lane]).len == 0
			assert m.dma_off() || m.regs[mw_ecam + 4] & 4 == 0
		}
		assert m.violations == [], m.told()
	}
}

fn test_an_endpoint_that_does_not_stop() {
	mut m := mastering_model()
	m.ignore = 0
	assert !m.port.cycle()
	assert m.port.stop.stage == .quiesce
	assert m.trace.filter(it.place in [.port, .perst, .lane]).len == 0
	// The bridge is closed whatever the endpoint does.
	assert m.regs[mw_ecam + 4] & 7 == 0
	assert !m.port.ready
}

// Failures on the way: the bridge is closed, the endpoint not told anything while its
// link is down, and nothing works from then on.
fn assert_dead(mut m Model, stage Stage) {
	assert !m.port.ready
	assert m.port.stop.stage == stage, m.told()
	assert m.violations == [], m.told()
	assert m.regs[mw_ecam + 4] & 7 == 0
	for function in 0 .. 3 {
		assert m.regs[function_base(function) + 4] & 4 == 0
	}
	writes := m.trace.len
	assert !m.port.master(0, true) && !m.port.cycle() && !m.port.enumerate()
	assert m.port.config_read32(0, 0) == 0xffffffff
	assert m.port.register_read32(0, 0x8000) == 0xffffffff
	m.port.register_write32(0, 0x9000, 1)
	m.port.config_write32(0, 0xf88, 1)
	assert m.port.reserve(0x4000) == 0
	assert !m.port.publish()
	assert m.trace.len == writes
	assert m.violations == [], m.told()
}

fn test_a_link_that_does_not_reach_l2() {
	mut m := mastering_model()
	m.never_l2 = true
	assert !m.port.cycle()
	assert m.port.stop.what == 'L2'
	assert m.trace.filter(it.place in [.perst, .lane]).len == 0
	assert_dead(mut m, .turn_off)
}

fn test_a_port_that_does_not_get_ready_again() {
	mut m := mastering_model()
	m.never_ready = true
	assert !m.port.cycle()
	assert_dead(mut m, .enable)
}

fn test_a_link_that_does_not_come_back() {
	mut m := mastering_model()
	m.never_links = true
	assert !m.port.cycle()
	assert_dead(mut m, .link)
	assert m.trace.filter(it.place == .endpoint).len == 2
}

fn test_an_n1_that_does_not_come_back() {
	mut m := mastering_model()
	m.lost = false
	m.identity = 0x1900106b
	assert m.port.read32(function_base(0)) == 0x1900106b
	// Gone from where it is asked for again.
	m.never_drains = false
	m.ignore = -1
	mut count := 0
	_ = count
	m.port.hw.read32 = fn (context voidptr, address u64) u32 {
		m := unsafe { &Model(context) }
		if address == 0x10_0010_0000 && m.cycles == 1 {
			return 0xffffffff
		}
		return model_read32(context, address)
	}
	assert !m.port.cycle()
	assert m.port.stop.what == 'the N1 did not come back'
	assert_dead(mut m, .restore)
	assert m.trace.filter(it.place == .endpoint && it.value & 4 != 0 && it.offset == 4).len == 0
}

fn test_a_route_that_does_not_come_back() {
	reference := want_cycle()
	mut spot := 0
	for reference[spot].place != .port || reference[spot].offset != 0x3004
		|| reference[spot].set == 0 {
		spot++
	}
	mut m := mastering_model()
	m.ignore = spot
	assert !m.port.cycle()
	assert m.trace.filter(it.place == .perst).len == 1
	assert_dead(mut m, .restore)
}

fn test_a_lane_without_its_clock_the_second_time() {
	mut m := mastering_model()
	m.no_lane_ack = true
	assert !m.port.cycle()
	assert m.trace.filter(it.place == .perst).len == 1
	assert_dead(mut m, .link)
}

fn test_a_dart_that_lost_its_setup() {
	for spot in [mw_dart + 0x1404, mw_dart + 0x1004] {
		for value in [u32(0), 1, 3] {
			mut m := mastering_model()
			m.regs[spot] = value
			assert !m.port.cycle()
			assert m.port.stop.address == spot && m.port.stop.value == value
			// Since it came back the endpoint was told nothing but to answer nobody.
			assert m.trace.filter(it.place == .endpoint).map(it.value) == [u32(0x402), 0x10b, 0]
			assert_dead(mut m, .restore)
		}
	}
}

fn test_the_ssd_is_looked_at_after_it() {
	mut m := mastering_model()
	m.regs[mw_sart + 4] ^= 1
	assert !m.port.cycle()
	assert m.port.stop.address == mw_sart + 4
	assert m.regs[mw_ecam + 4] & 7 == 0
	assert m.regs[function_base(0) + 4] & 4 == 0
}

fn test_bars_that_take_a_while() {
	mut m := mastering_model()
	m.port.hw.write32 = fn (context voidptr, address u64, value u32) {
		mut m := unsafe { &Model(context) }
		// The first three writes of BAR 0 after the reset are lost.
		if address == 0x10_0010_0010 && m.cycles == 1 && m.pending[1] < 3 {
			m.pending[1]++
			return
		}
		model_write32(context, address, value)
	}
	assert m.port.cycle(), m.told()
	assert m.violations == [], m.told()
	assert m.regs[function_base(0) + 0x10] == 0x8400000c
}

fn test_functions_that_are_there_are_not_cycled() {
	mut m := running_model(true, false)
	assert m.port.enumerate(), m.told()
	m.trace.clear()
	assert !m.port.cycle()
	assert m.trace.len == 0
	assert m.port.ready
}

fn test_a_restart_finds_the_port_as_iboot_leaves_it() {
	mut m := mastering_model()
	m.parking = true
	m.port.park()
	assert m.violations == [], m.told()
	mut want := [changed16(.endpoint, 0x52, 1, 0), changed16(.endpoint, 0x04, 4, 0)]
	want << want_down()
	difference := differs(m.trace, want)
	assert difference == '', difference
	assert m.regs[mw_perst] & 0x27f == 0x202
	assert m.regs[mw_port + 0x800] & 1 == 0
	assert !m.port.ready
	m.trace.clear()
	m.port.park()
	assert m.trace.len == 0
}

fn test_a_restart_after_a_link_that_failed() {
	mut m := mastering_model()
	m.never_links = true
	assert !m.port.cycle()
	m.trace.clear()
	m.port.park()
	assert m.violations == [], m.told()
	// No message to nobody.
	assert m.trace.filter(it.place == .port && it.offset == 0x88).len == 0
	assert m.trace.filter(it.place == .perst && it.value & 1 == 0).len == 1
}

// Each register that is waited for on the way down, never becoming what it should.
fn test_what_the_cycle_waits_for_and_never_comes() {
	for f in [
		[mw_port + 0x88, u64(0x11), u64(Stage.turn_off), mw_perst, 0],
		[mw_port + 0x820, u64(0), u64(Stage.disable), mw_port + 0x13c, 0],
		[mw_port + 0x820, u64(0x00010005), u64(Stage.disable), mw_port + 0x13c, 0],
		[mw_ecam + 0x728, u64(0x14), u64(Stage.disable), mw_port + 0x82c, 0],
		[mw_port + 0xa8, u64(0), u64(Stage.disable), mw_port + 0x82c, 0],
		[mw_port + 0xa8, u64(1), u64(Stage.disable), mw_port + 0x82c, 1],
		[mw_port + 0x804, u64(1), u64(Stage.disable), mw_port + 0x82c, 4],
	] {
		mut m := mastering_model()
		m.frozen[f[0]] = u32(f[1])
		start := m.clock
		assert !m.port.cycle(), '${f[0]:x}'
		assert m.clock - start < 3_000_000
		assert m.port.stop.address == f[0], '${f[0]:x} ${m.told()}'
		assert int(m.port.stop.stage) == int(f[2])
		place, _, offset := place_of(f[3])
		assert written(m, place, offset) == int(f[4]), '${f[0]:x} ${m.told()}'
		assert m.violations == [], m.told()
		assert !m.port.ready && m.regs[mw_ecam + 4] & 7 == 0
		assert m.regs[function_base(0) + 4] & 4 == 0
	}
}
