// SPDX-License-Identifier: GPL-2.0-only
// Copyright (c) 2026 Alexander Medvednikov
//
// The three functions: BARs, routes, streams, bus mastering and the accessors.
module port

fn test_enumeration_every_write_is_the_references() {
	mut m := running_model(true, false)
	assert m.port.enumerate(), m.told()
	assert m.violations == [], m.told()
	difference := differs(m.trace, want_enumeration(m))
	assert difference == '', difference
	for function in 0 .. 3 {
		assert m.port.function[function].identity == u32(0x1901106b) + u32(function) << 16
		assert m.translates(function + 1)
		assert m.regs[mw_port + 0x3004 + u64(4 * function)] == u32(0x80010100) +
			u32(function) * 0x10001
	}
	// Nothing but Control reaches memory until it is said.
	assert m.regs[function_base(1) + 4] & 0xffff == 0x402
	assert m.regs[function_base(2) + 4] & 0xffff == 0x402
	writes := m.trace.len
	assert !m.port.enumerate()
	assert m.trace.len == writes
}

fn test_bars_of_every_kind() {
	for variant in 0 .. 3 {
		mut m := running_model(variant == 0, variant == 2)
		assert m.port.enumerate(), m.told()
		assert m.violations == [], m.told()
		mut seen := []Span{}
		for span in m.spans() {
			assert span.first >= mw_window_bus && span.end <= mw_window_bus + mw_window_size
			for other in seen {
				assert span.end <= other.first || span.first >= other.end
			}
			seen << span
		}
		assert seen.len == 4
		for function in 0 .. 3 {
			m.regs[mw_bar + (u64(function) << 28) + 8] = u32(0x55 + function)
			assert m.port.register_read32(function, 8) == u32(0x55 + function)
			m.port.register_write32(function, 12, u32(0x66 + function))
			assert m.regs[mw_bar + (u64(function) << 28) + 12] == u32(0x66 + function)
		}
		assert m.violations == [], m.told()
	}
}

fn test_bars_that_are_not_as_they_must_be() {
	for variant in 0 .. 3 {
		mut m := new_model()
		m.port.hw.read32 = match variant {
			0 {
				// Too small for the registers of Control.
				fn (context voidptr, address u64) u32 {
					value := model_read32(context, address)
					return if address == 0x10_0010_0010 && value == 0xffff000c {
						u32(0xffffc00c)
					} else {
						value
					}
				}
			}
			1 {
				// Bigger than all there is.
				fn (context voidptr, address u64) u32 {
					value := model_read32(context, address)
					return if address == 0x10_0010_0010 && value == 0xffff000c {
						u32(0xf000000c)
					} else {
						value
					}
				}
			}
			else {
				// I/O.
				fn (context voidptr, address u64) u32 {
					value := model_read32(context, address)
					return if address == 0x10_0010_0010 && value == 0xffff000c {
						u32(0xffffff01)
					} else {
						value
					}
				}
			}
		}
		m.quiet = true
		assert !m.port.open()
		assert m.port.stop.stage == .resources, m.told()
		assert m.regs[function_base(0) + 4] & 6 == 0
		assert m.regs[mw_ecam + 4] & 7 == 0
	}
}

fn test_a_function_that_is_missing() {
	for spot in [u64(0x10_0010_1000), 0x10_0010_2000] {
		for wrong in [u32(0xffffffff), 0x1901106b, 0x19021064] {
			mut m := running_model(true, false)
			m.regs[spot] = wrong
			assert !m.port.enumerate()
			assert m.port.stop.address == spot && m.port.stop.value == wrong
			assert m.port.stop.stage == .enumeration
			assert m.violations == [], m.told()
			assert !m.port.ready && !m.port.enumerated
			// A failure leaves nobody to reach memory, Control least of all.
			assert m.regs[mw_ecam + 4] & 7 == 0
			for function in 0 .. 3 {
				assert m.regs[function_base(function) + 4] & 4 == 0
			}
		}
	}
}

fn test_functions_do_not_come_before_the_cycle() {
	mut m := new_model()
	assert m.port.open()
	m.trace.clear()
	assert !m.port.enumerate()
	assert m.trace.filter(it.place != .root && it.place != .endpoint).len == 0
	assert m.regs[function_base(0) + 4] & 4 == 0
	assert m.violations == [], m.told()
}

fn test_a_function_that_already_reaches_memory_or_interrupts() {
	for variant in 0 .. 3 {
		mut m := running_model(true, false)
		match variant {
			0 { m.regs[function_base(1) + 4] |= 4 }
			1 { m.regs[function_base(2) + 0x50] |= 0x10000 }
			else { m.regs[mw_port + 0x300c] = 0x80030102 }
		}
		assert !m.port.enumerate()
		assert m.regs[mw_ecam + 4] & 7 == 0
		assert m.regs[function_base(0) + 4] & 4 == 0
	}
}

fn test_master_is_given_and_taken() {
	mut m := running_model(true, false)
	assert !m.port.master(1, true) && !m.port.master(2, true)
	assert !m.port.master(3, true) && !m.port.master(-1, true)
	assert m.trace.len == 0
	assert m.port.enumerate()
	m.trace.clear()
	for function in 0 .. 3 {
		assert m.port.master(function, true)
		assert m.regs[function_base(function) + 4] & 0xffff == 0x406
	}
	for function in 0 .. 3 {
		m.pending[function] = function
		start := m.clock
		assert m.port.master(function, false)
		assert m.regs[function_base(function) + 4] & 0xffff == 0x402
		assert m.clock - start >= u64([0, 100_000, 300_000][function])
	}
	assert m.trace.all(it.place == .endpoint && it.offset == 4 && it.width == 2)
	assert m.violations == [], m.told()
}

fn test_master_that_does_not_take_or_does_not_end() {
	mut m := running_model(true, false)
	assert m.port.enumerate()
	m.trace.clear()
	m.ignore = 0
	assert !m.port.master(1, true)
	m.ignore = -1
	assert m.port.master(1, true)
	m.trace.clear()
	m.ignore = 0
	assert !m.port.master(1, false)
	m.ignore = -1
	m.pending[1] = 100
	m.never_drains = true
	start := m.clock
	assert !m.port.master(1, false)
	assert m.clock - start >= 700_000 && m.clock - start < 800_000
	assert m.regs[function_base(1) + 4] & 4 == 0
}

// Accesses of 32 bits to a configuration word, of functions that are there, of words
// that exist, while the link is up: all else is answered as by nobody.
fn test_the_accessors_are_bounded() {
	mut m := running_model(true, false)
	assert m.port.enumerate()
	m.trace.clear()
	m.port.config_write32(0, 0xf88, 0x1000)
	m.port.config_write32(2, 0xf90, 0x2000)
	assert m.port.config_read32(0, 0xf88) == 0x1000
	assert m.port.config_read32(2, 0xf90) == 0x2000
	assert m.trace.len == 2 && m.trace.all(it.width == 4)
	for offset in [u32(0xf89), 0x1000, 0x1f88, 0xfffffffc] {
		assert m.port.config_read32(0, offset) == 0xffffffff
		m.port.config_write32(0, offset, 1)
	}
	for offset in [u32(0x10000), 0xfffe, 0xffffffff, 0xfffffffc] {
		assert m.port.register_read32(1, offset) == 0xffffffff
		m.port.register_write32(1, offset, 1)
	}
	for function in [-1, 3, 100] {
		assert m.port.config_read32(function, 0) == 0xffffffff
		assert m.port.register_read32(function, 0) == 0xffffffff
		m.port.config_write32(function, 0, 1)
		m.port.register_write32(function, 0, 1)
		assert !m.port.master(function, false)
	}
	assert m.trace.len == 2
	// The link goes down by itself.
	m.up = false
	m.training_at = 0
	m.regs[mw_port + 0x80] = 0
	assert m.port.config_read32(0, 0xf88) == 0xffffffff
	m.port.config_write32(0, 0xf88, 1)
	assert !m.port.master(0, true) && !m.port.master(0, false)
	assert m.trace.len == 2
	assert m.violations == [], m.told()
}
