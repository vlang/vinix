// SPDX-License-Identifier: GPL-2.0-only
// Copyright (c) 2026 Alexander Medvednikov
//
// The port from iBoot's state to an N1 that answers, and everything on the way that may
// not be as expected.
module port

// It ended as it should have: refused, nothing forbidden done, nobody reaching memory,
// and nothing written after the first value that was not as expected but to close that.
fn assert_stopped(mut m Model, stage Stage, writes int) {
	assert !m.port.ready, 'went on'
	assert m.violations == [], m.told()
	assert m.port.stop.what.len != 0, m.told()
	assert m.port.stop.stage == stage, m.told()
	assert m.dma_off(), m.told()
	for i in writes .. m.trace.len {
		a := m.trace[i]
		closing := (a.place in [.root, .endpoint] && a.offset == 4 && a.width == 2 && a.value & 4 == 0)
			|| (a.place == .endpoint && a.offset == 0x52 && a.width == 2 && a.value & 1 == 0)
		assert closing, '${a.place} ${a.offset:x} <- ${a.value:x} after it should have stopped, ${m.told()}'
	}
}

fn test_cold_every_write_is_the_references() {
	m := opened_model()
	difference := differs(m.trace, want_cold(m))
	assert difference == '', difference
	assert m.settled == ['GPIO', 'APCIE_GP', 'FAB6_SOC', 'APHY_GP_AUS5_A']
	assert m.powered == ['APCIE_SYS_GP', 'APCIE_PHY_SW', 'APHY_GP_AUS5']
	assert m.levels == [u32(0), 1]
	assert m.port.ready && !m.port.adopted && m.port.stage == .done
	assert m.port.link_speed == 1 && m.port.link_width == 1
	assert m.port.function[0].identity == 0x1900106b
	assert m.port.stop.what == ''
}

fn test_cold_leaves_the_functions_without_memory_and_interrupts() {
	mut m := opened_model()
	assert m.regs[function_base(0) + 4] & 0xffff == 0x402
	assert m.regs[mw_port + 0x124] & 1 == 0
	assert m.regs[mw_port + 0x104] == 0xffffffff
	// One message, to memory, and none can be sent yet.
	assert m.regs[function_base(0) + 0x50] >> 16 == 0x8b
	assert !m.send(0, 0) && m.arrived.len == 0
	assert m.dma_off() == false // the bridge itself is open
	for function in 0 .. 3 {
		assert m.regs[function_base(function) + 4] & 4 == 0
	}
}

fn test_it_opens_once() {
	mut m := opened_model()
	writes := m.trace.len
	assert !m.port.open()
	assert m.trace.len == writes
	assert m.port.ready
}

fn test_nothing_is_touched_before_it_is_opened() {
	mut m := new_model()
	assert !m.port.master(0, true)
	assert !m.port.enumerate()
	assert !m.port.cycle()
	assert m.port.config_read32(0, 0) == 0xffffffff
	assert m.port.register_read32(0, 0x8000) == 0xffffffff
	m.port.config_write32(0, 4, 6)
	m.port.register_write32(0, 0x9000, 1)
	m.port.park()
	assert m.port.reserve(0x4000) == 0
	assert m.trace.len == 0 && m.violations == []
}

// Each write that the references read back, left without effect: it must end there.
fn test_a_write_that_does_not_take_ends_it() {
	reference := opened_model()
	want := want_cold(reference)
	mut tried := 0
	for i, w in want {
		// One that changes nothing cannot fail to.
		if !w.checked || reference.trace[i].old == reference.trace[i].value {
			continue
		}
		mut m := new_model()
		m.ignore = i
		assert !m.port.open(), 'write ${i}, ${w.place} ${w.offset:x}, did not take and nobody noticed'
		// What is found missing after a whole list was written, after the list.
		mut last := i + 1
		if w.place in [.axi2af, .phy] && w.offset != 0x4000 {
			for last < want.len && want[last].place == w.place && want[last].offset != 0x4000 {
				last++
			}
		} else if i > 0 && w.place == .root && w.offset in [u64(0x78), 0x194, 0xb80] {
			for last < want.len && want[last].offset in [u64(0x78), 0x194, 0xb80] {
				last++
			}
		} else if w.place == .port && w.offset in [u64(0x140), 0x144, 0x8a8, 0x8ac] {
			for last < want.len && want[last].offset in [u64(0x140), 0x144, 0x8a8, 0x8ac] {
				last++
			}
		}
		assert m.dma_off(), m.told()
		for k in last .. m.trace.len {
			a := m.trace[k]
			off := a.place == .endpoint && a.offset == 0x52 && a.value & 1 == 0
			assert off || (a.offset == 4 && a.value & 4 == 0 && a.place in [
				Where.root,
				.endpoint,
			]), 'write ${i} (${w.place} ${w.offset:x}) did not take, but ${a.place} ${a.offset:x} was written'
		}
		tried++
	}
	assert tried > 40, '${tried}'
}

fn test_a_tunable_that_reads_back_otherwise() {
	for spot in [mw_axi2af + 0x100, mw_phy + 0x20000, mw_port + 0x8a8, mw_ecam + 0xb80] {
		mut m := new_model()
		m.one_bit[spot] = 1
		if spot == mw_ecam + 0xb80 {
			m.one_bit[spot] = 0x02
		}
		if spot == mw_phy + 0x20000 {
			// This one is cleared: it stays set.
			m.one_bit.delete(spot)
			m.regs[spot] = 4
			m.ignore = 1 + tune_axi2af.len + 1
		}
		assert !m.port.open(), '${spot:x}'
		assert m.port.stop.address == spot, m.told()
		assert m.violations == [], m.told()
		assert m.dma_off()
	}
}

fn test_the_excused_bits_of_axi2af_and_no_others() {
	// 0x100 is not excused bit 31, 0x310 not bit 31, and 0x440 not bit 23.
	for spot in [[u64(0x310), 0x80000000], [u64(0x100), 0x20], [u64(0x4), 0x20000]] {
		mut m := new_model()
		m.one_bit[mw_axi2af + spot[0]] = u32(spot[1])
		assert !m.port.open()
		assert m.port.stop.address == mw_axi2af + spot[0], m.told()
		assert m.port.stop.stage == .shared
	}
}

fn test_tunables_that_are_not_such_a_list_are_refused_before_anything_is_written() {
	for variant in 0 .. 8 {
		mut m := new_model()
		mut bytes := tune_bytes(0x140, 1, 1)
		match variant {
			0 { bytes = []u8{} }
			1 { bytes << 0 }
			2 { bytes[4] = 8 }
			3 { bytes[0] = 0x42 }
			4 { bytes[12] = 1 }
			5 { bytes[20] = 1 }
			6 { bytes[3] = 0x01 }
			else { bytes[4] = 2 }
		}
		list := Tunables{
			data:   bytes.data
			length: u32(bytes.len)
		}
		match variant % 4 {
			0 { m.port.board.config_tunables = list }
			1 { m.port.board.gen3_tunables = list }
			2 { m.port.board.axi2af_tunables = list }
			else { m.port.board.phy_tunables = list }
		}
		m.clock = 0
		assert !m.port.open(), '${variant}'
		assert m.trace.len == 0 && m.clock == 0 && m.powered.len == 0
		assert m.port.stop.stage == .board
	}
}

fn test_a_board_without_something_is_refused_before_anything_is_touched() {
	for variant in 0 .. 29 {
		mut m := new_model()
		mut b := unsafe { &m.port.board }
		match variant {
			0 { b.ecam = 0 }
			1 { b.rc = 0 }
			2 { b.phy = 0 }
			3 { b.phy_ctl = 0 }
			4 { b.axi2af = 0 }
			5 { b.aus5_top = 0 }
			6 { b.aus5_aon = 0 }
			7 { b.lane = 0 }
			8 { b.i2axi = 0 }
			9 { b.perst = 0 }
			10 { b.dart = 0 }
			11 { b.ports[3] = 0 }
			12 { b.storage_ps[5] = 0 }
			13 { b.window_size = 0x9000000 }
			14 { b.window_bus = 0xc0000000 + 0x1000 }
			15 { b.window_bus = 0xf0000000 }
			16 { b.tables_size -= 0x4000 }
			17 { b.tables_address += 0x1000 }
			18 { b.phy_span = 0x4000 }
			19 { b.port_span = 0x3800 }
			20 { b.tables = unsafe { nil } }
			21 { b.messages = unsafe { nil } }
			22 { b.messages_address = 0 }
			23 { b.messages_address += 0x1000 }
			// Doorbells that messages to memory would ring.
			24 { b.doorbell = 0xf0000000 }
			25 { b.doorbell = 0xf0008ffc }
			26 { b.doorbell = 0xf000bfff }
			27 { b.doorbell = 0xc0001000 }
			else { b.dart_span = 0x1000 }
		}
		m.clock = 0
		assert !m.port.open(), '${variant}'
		assert m.trace.len == 0 && m.clock == 0 && m.port.stop.stage == .board
	}
}

fn test_the_power_closure() {
	for name in ['GPIO', 'APCIE_GP', 'FAB6_SOC', 'APHY_GP_AUS5_A'] {
		mut m := new_model()
		m.domains[name] = 0
		assert !m.port.open()
		assert m.powered.len == 0 && m.trace.len == 0
		assert m.port.stop.what == name && m.port.stop.stage == .power
		m = new_model()
		m.domains.delete(name)
		assert !m.port.open()
		assert m.powered.len == 0
	}
	for i, name in ['APCIE_SYS_GP', 'APCIE_PHY_SW', 'APHY_GP_AUS5'] {
		mut m := new_model()
		m.domains[name] = -1
		assert !m.port.open()
		assert m.powered.len == i + 1
		assert_stopped(mut m, .power, 0)
	}
}

fn test_perst_that_is_not_held_is_not_ours() {
	for pad in [u32(0x40303), 0x40300, 0x40322, 0x40204] {
		mut m := new_model()
		m.regs[mw_perst] = pad
		assert !m.port.open()
		assert m.powered.len == 0
		assert_stopped(mut m, .power, 0)
	}
}

fn test_a_pad_that_is_locked() {
	mut m := new_model()
	m.regs[mw_perst] |= 1 << 21
	assert !m.port.open()
	assert m.port.stop.address == mw_perst
	assert m.trace.filter(it.place == .perst).len == 0
	assert m.trace.filter(it.place == .port && it.offset == 0x80 && it.value & 1 != 0).len == 0
	assert_stopped(mut m, .link, m.trace.len)
}

fn test_another_port_with_a_link_keeps_the_shared_phy_from_being_started() {
	mut m := new_model()
	m.other_link = true
	assert !m.port.open()
	assert_stopped(mut m, .shared, 0)
}

fn test_a_shared_phy_that_is_neither_cold_nor_up() {
	mut m := new_model()
	m.status4 = 1
	assert !m.port.open()
	assert_stopped(mut m, .shared, 0)
}

fn test_a_shared_phy_that_is_up_is_left_alone() {
	mut m := new_model()
	m.status4 = 1
	m.rc_run = 1
	m.regs[mw_rc + 0x50] = 1
	m.regs[mw_phy + 0x4000] = 1
	m.regs[mw_phy_ctl] = 1 << 27
	m.shared_phy = 1
	ok := m.port.open()
	assert ok, m.told()
	assert m.violations == [], m.told()
	want := want_cold(m)[want_shared().len..]
	difference := differs(m.trace, want)
	assert difference == '', difference
}

fn test_the_smc_refuses() {
	for level in [0, 1] {
		mut m := new_model()
		m.smc_refuses = level
		assert !m.port.open()
		assert_stopped(mut m, .reset, want_shared().len)
	}
}

fn test_a_port_that_never_gets_ready() {
	mut m := new_model()
	m.never_ready = true
	before := m.clock
	assert !m.port.open()
	assert m.port.stop.what == 'port ready'
	assert m.clock - before < 2_000_000
	assert_stopped(mut m, .enable, m.trace.len)
	assert m.trace.filter(it.place in [.root, .lane, .perst]).len == 0
}

fn test_a_lane_without_its_clock() {
	mut m := new_model()
	m.no_lane_ack = true
	assert !m.port.open()
	assert_stopped(mut m, .link, m.trace.len)
	assert m.trace.filter(it.place == .perst).len == 0
	m = new_model()
	m.regs[mw_lane] |= 1 << 28
	assert !m.port.open()
	assert m.trace.filter(it.place == .lane).len == 0
}

fn test_a_link_that_never_comes_up() {
	mut m := new_model()
	m.never_links = true
	before := m.clock
	assert !m.port.open()
	assert m.port.stop.what == 'link up' && m.port.stop.address == mw_port + 0x208
	assert m.clock - before > 1_000_000 && m.clock - before < 3_000_000
	assert_stopped(mut m, .link, m.trace.len)
	// Nothing behind the port was looked at, nor its DART.
	assert m.trace.filter(it.place in [.endpoint, .dart, .bar]).len == 0
	assert m.trace.filter(it.place == .port && it.offset >= 0x3000).len == 0
	assert !m.port.master(0, true) && !m.port.cycle() && !m.port.enumerate()
	assert m.port.config_read32(0, 0) == 0xffffffff
	assert m.violations == [], m.told()
}

fn test_an_endpoint_that_is_no_n1() {
	for identity in [u32(0xffffffff), 0x1902106b, 0x812710ec, 0] {
		mut m := new_model()
		m.identity = identity
		m.endpoint_defaults()
		assert !m.port.open()
		assert m.port.stop.value == identity
		assert_stopped(mut m, .numbers, m.trace.len)
		assert m.trace.filter(it.place == .endpoint).len == 0
	}
	mut m := new_model()
	m.identity = 0x1901106b
	m.endpoint_defaults()
	assert m.port.open(), m.told()
}

// What m1n1 and Linux check of the handover, each wrong by one bit.
fn test_the_handover_checks() {
	for variant in 0 .. 17 {
		mut m := new_model()
		base := function_base(0)
		match variant {
			0 { m.regs[mw_port + 0x3000 + 4 * 63] = 0x80000000 }
			1 { m.regs[base + 4] |= 2 }
			2 { m.regs[base + 4] |= 4 }
			3 { m.regs[mw_dart + 0x200] = 1 }
			4 { m.regs[mw_dart + 0x208] = 1 }
			5 { m.regs[mw_dart + 0xc00] = 2 }
			6 { m.regs[mw_ecam + 0x3c] |= 0x400000 }
			7 { m.regs[base + 0x0c] = 0x00810000 }
			8 { m.regs[base + 0x50] |= 0x10000 }
			9 { m.regs[base + 0x50] = 0x008a7009 } // no MSI at all
			10 { m.regs[base + 0x34] = 0x3c }
			11 { m.regs[base + 0x70] = 0x00024010 } // the capabilities go in a circle
			12 { m.regs[mw_ecam] = 0x100d106b }
			13 { m.regs[base + 0x40] = 0x48035009 } // no power management
			14 { m.regs[base + 0x50] = 0x808a7011 } // MSI-X, enabled
			15 { m.regs[base + 0x50] = 0x000a7005 } // MSI without 64 bits
			else { m.regs[base + 0x70] = 0x00020009 }
		}
		// None of that is the model's fault.
		m.quiet = true
		assert !m.port.open(), '${variant}'
		m.quiet = false
		assert m.port.stop.stage == .adoption, '${variant}: ${m.told()}'
		assert m.trace.filter(it.place in [.endpoint, .dart]).len == 0, '${variant}'
		assert m.trace.filter(it.place == .port && it.offset >= 0x3000).len == 0, '${variant}'
		assert m.trace.filter(it.place == .root && it.offset == 4).len == 0, '${variant}'
	}
}

fn test_a_port_found_with_a_link_is_taken_over_as_it_is() {
	mut first := opened_model()
	// As iBoot or a loader would have left it: numbered, nothing open.
	mut m := new_model()
	m.regs = first.regs.clone()
	for name in ['APCIE_SYS_GP', 'APCIE_PHY_SW', 'APHY_GP_AUS5'] {
		m.domains[name] = 1
	}
	m.levels = [u32(0), 1]
	m.resets = [u64(1), 2]
	m.up = true
	m.up_at = 1
	m.clock = 1_000_000
	m.ready_at = 2
	m.rc_run = 1
	m.status4 = 1
	m.perst_up = true
	m.refclk_at = 1
	m.regs[mw_port + 0x3004] = 0
	m.regs[mw_ecam + 4] = 0x00100000
	m.regs[mw_ecam + 0x80] = 0x10110000
	m.endpoint_defaults()
	for i in 0 .. 19 {
		m.regs[mw_dart + 0x1000 + u64(4 * i)] = 0
		m.regs[mw_dart + 0x1400 + u64(4 * i)] = 0
	}
	m.regs[mw_dart + 0xc00] = 0
	m.regs[mw_dart + 0x4000] = 4
	ok := m.port.open()
	assert ok, m.told()
	assert m.violations == [], m.told()
	assert m.port.adopted
	assert m.powered.len == 0 && m.settled.len == 0
	want := want_cold(m)
	mut from := 0
	for want[from].place != .root || want[from].offset != 0x18 {
		from++
	}
	difference := differs(m.trace, want[from + 1..])
	assert difference == '', difference
}

fn test_bus_numbers_as_found_must_be_a_loader_s() {
	for numbers in [u32(0x00020100), 0x00010101, 0x00050500, 0x00010200] {
		mut m := new_model()
		m.regs[mw_ecam + 0x18] = numbers
		assert !m.port.open()
		assert m.port.stop.address == mw_ecam + 0x18, '${numbers:x} ${m.told()}'
		assert m.trace.filter(it.place == .endpoint).len == 0
	}
}

fn test_a_link_that_may_idle_is_kept_from_it() {
	mut m := new_model()
	m.regs[function_base(0) + 0x80] |= 0x103
	assert m.port.open(), m.told()
	assert m.violations == [], m.told()
	assert m.regs[function_base(0) + 0x80] & 0x103 == 0
	assert m.regs[mw_ecam + 0x80] & 0x103 == 0
	m = new_model()
	m.regs[mw_ecam + 0x80] |= 2
	m.quiet = true
	assert m.port.open(), m.told()
	assert m.regs[mw_ecam + 0x80] & 0x103 == 0
}

// What is printed of a failure reads no register that has no power, and writes none.
fn test_the_condition_can_be_asked_for_whatever_happened() {
	for variant in 0 .. 7 {
		mut m := new_model()
		match variant {
			0 { m.domains['GPIO'] = 0 }
			1 { m.domains['APHY_GP_AUS5'] = -1 }
			2 { m.other_link = true }
			3 { m.smc_refuses = 1 }
			4 { m.never_ready = true }
			5 { m.never_links = true }
			else {}
		}
		assert m.port.open() == (variant == 6)
		writes := m.trace.len
		condition := m.port.condition()
		assert condition.known == (variant > 4)
		assert condition.ltssm == [u32(0), 0, 0, 0, 0, 3, 0x11][variant]
		assert m.trace.len == writes
		assert m.violations == [], m.told()
	}
}

struct Frozen {
	address u64
	value   u32
	stage   Stage
	// The last write that may be made, and how often one of it is.
	place  Where
	offset u64
	times  int
}

// Each register that is waited for, never becoming what it should: the next step is not
// taken.
fn test_what_is_waited_for_and_never_comes() {
	for f in [
		Frozen{mw_top + 0x94, 3, .power, .aon, 0x5c, 0},
		Frozen{mw_phy + 0x4000, 0, .shared, .phy_ctl, 0x04, 0},
		Frozen{mw_phy_ctl + 8, 0, .shared, .phy_ctl, 0x04, 1},
		Frozen{mw_rc + 0x58, 0, .shared, .port, 0x88, 0},
		Frozen{mw_port + 0xa8, 0x10001, .enable, .port, 0x82c, 1},
		Frozen{mw_port + 0xa8, 0, .enable, .port, 0x82c, 2},
		Frozen{mw_port + 0x804, 0, .enable, .port, 0x800, 2},
		Frozen{mw_port + 0x208, 0x1004, .enable, .root, 0x8bc, 0},
		Frozen{mw_lane, 0x80000011, .link, .lane, 0, 1},
		Frozen{mw_port + 0x208, 0x1000, .link, .root, 0x18, 0},
	] {
		mut m := new_model()
		m.frozen[f.address] = f.value
		if f.stage == .link && f.address == mw_lane {
			// The first clock answers, the second does not.
			m.frozen.delete(mw_lane)
			m.port.hw.read32 = fn (context voidptr, where u64) u32 {
				return model_read32(context, where) & if where == mw_lane {
					~u32(8)
				} else {
					~u32(0)
				}
			}
		}
		start := m.clock
		assert !m.port.open(), '${f.address:x}'
		assert m.clock - start < 3_000_000
		assert m.port.stop.stage == f.stage, '${f.address:x} ${m.told()}'
		assert m.port.stop.address == f.address, '${f.address:x} ${m.told()}'
		want := if f.address == mw_lane { 2 } else { f.times }
		assert written(m, f.place, f.offset) == want, '${f.address:x} ${m.told()}'
		assert m.violations == [], m.told()
		assert m.dma_off()
	}
}

// Status 4 of the PHY comes and status 0 does not.
fn test_the_second_step_of_the_phy_is_waited_for() {
	mut m := new_model()
	m.port.hw.read32 = fn (context voidptr, where u64) u32 {
		return model_read32(context, where) & if where == mw_phy_ctl + 8 {
			~u32(1)
		} else {
			~u32(0)
		}
	}
	assert !m.port.open()
	assert m.port.stop.what == 'PHY status bit 0'
	assert written(m, .phy, 0x4000) == 0
	assert m.violations == [], m.told()
}

// What Linux requires of a port it takes over, of a link that did come up: each not so
// when it is looked at then.
fn test_the_port_is_looked_at_before_anybody_is_let_through() {
	for wrong in [
		[mw_rc + 0x50, u64(0)],
		[mw_rc + 0x58, u64(0)],
		[mw_port + 0x804, u64(0)],
		[mw_port + 0x208, u64(0x1005)],
		[mw_port + 0x208, u64(0x1000)],
		[mw_port + 0x80, u64(0)],
		[mw_port + 0x800, u64(0x1)],
		[mw_port + 0x800, u64(0x100)],
		[mw_port + 0x82c, u64(0x10001)],
		[mw_port + 0x82c, u64(0)],
		[mw_lane, u64(0x60e)],
		[mw_lane, u64(0x61f)],
		[mw_lane, u64(0x20f)],
		[mw_lane, u64(0x1000060f)],
		// x2, x0, and still training.
		[mw_ecam + 0x80, u64(0x10210400)],
		[mw_ecam + 0x80, u64(0x10010400)],
		[mw_ecam + 0x80, u64(0x18110400)],
	] {
		mut m := new_model()
		m.disturb_address = wrong[0]
		m.disturb_value = u32(wrong[1])
		m.port.hw.read32 = fn (context voidptr, where u64) u32 {
			mut m := unsafe { &Model(context) }
			value := model_read32(context, where)
			return if m.port.stage == .adoption && where == m.disturb_address {
				m.disturb_value
			} else {
				value
			}
		}
		assert !m.port.open(), '${wrong[0]:x} ${wrong[1]:x}'
		assert m.port.stop.stage == .adoption && m.port.stop.address == wrong[0], m.told()
		assert m.violations == [], m.told()
		assert m.trace.last().place == .root && m.trace.last().offset == 0x18
	}
}

// x1 at any speed up to Gen3, as the N1's ROM and its firmware have them.
fn test_the_speed_of_the_link() {
	for speed in [u32(1), 2, 3, 0, 4, 5] {
		mut m := new_model()
		m.disturb_value = speed
		m.port.hw.read16 = fn (context voidptr, where u64) u16 {
			mut m := unsafe { &Model(context) }
			value := model_read16(context, where)
			return if where == mw_ecam + 0x82 { u16(0x1010) | u16(m.disturb_value) } else { value }
		}
		assert m.port.open() == (speed in [u32(1), 2, 3]), '${speed}'
		assert m.violations == [], m.told()
		assert m.port.link_speed == speed
	}
}
