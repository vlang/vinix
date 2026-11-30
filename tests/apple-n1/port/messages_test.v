// SPDX-License-Identifier: GPL-2.0-only
// Copyright (c) 2026 Alexander Medvednikov
//
// What the functions signal goes to memory, through their route and the DART, and to
// nothing else; the model's send() is the function doing it.
module port

fn page_word(m &Model, function int, offset u64) u32 {
	return unsafe { *(&u32(u64(m.message_memory) + u64(function) * 0x4000 + offset)) }
}

// Nothing but the first word of a page is written, and that by its function.
fn assert_pages(m &Model, words []u32) {
	for function in 0 .. 3 {
		assert page_word(m, function, 0) == words[function], m.told()
		assert m.port.last_message(function) == words[function]
		for offset := u64(4); offset < 0x4000; offset += 4 {
			assert page_word(m, function, offset) == 0
		}
	}
	assert m.violations == [], m.told()
}

fn test_control_signals_into_its_page_from_the_first_boot_on() {
	mut m := opened_model()
	assert !m.send(0, 0)
	assert_pages(m, [u32(0), 0, 0])
	assert m.port.master(0, true)
	// One message is all it may send, whichever it would.
	for number in [u32(0), 1, 3, 31] {
		assert m.send(0, number)
		assert_pages(m, [u32(0xa5a0), 0, 0])
	}
	assert !m.send(1, 0) && !m.send(2, 0)
	assert m.port.master(0, false)
	assert !m.send(0, 0)
	assert_pages(m, [u32(0xa5a0), 0, 0])
}

fn test_it_signals_again_after_the_cycle() {
	mut m := mastering_model()
	assert m.port.cycle(), m.told()
	assert m.send(0, 0), m.told()
	assert_pages(m, [u32(0xa5a0), 0, 0])
	assert m.arrived == [[u32(0), 0xa5a0]]
}

fn test_every_function_signals_into_its_own_page() {
	mut m := running_model(true, false)
	assert m.port.enumerate(), m.told()
	for function in 1 .. 3 {
		assert m.port.master(function, true)
	}
	mut words := [u32(0), 0, 0]
	for number in [u32(0), 3, 8, 31] {
		for function in [2, 0, 1] {
			assert m.send(function, number), m.told()
			words[function] = u32(0xa5a0) + u32(function) * 0x100 + number
			assert_pages(m, words)
		}
	}
	for function in 0 .. 3 {
		assert m.regs[function_base(function) + 0x50] >> 16 == 0x00db
	}
}

// With three levels of tables and an older DART, and for BARs of every kind.
fn test_signals_whatever_the_dart() {
	for widths in [u32(0x2a240204), 0x2a2a0200, 0x2a2a0202, 0x2a2a0203] {
		mut m := new_model()
		m.regs[mw_dart + 8] = widths
		m.regs[mw_dart + 0x210] = 0
		assert m.port.open(), m.told()
		assert m.port.master(0, true)
		assert m.send(0, 0), m.told()
		assert_pages(m, [u32(0xa5a0), 0, 0])
	}
}

// The addresses, once more: in the DART's range, behind what is given out, and away from
// all that takes messages or registers.
fn test_the_pages_are_nobody_else_s() {
	mut m := running_model(true, false)
	for function in 0 .. 3 {
		address := message_address(function)
		assert address == 0xf0000000 + u64(function) * 0x4000
		assert address & 0x3fff == 0 && address + 0x4000 <= 0xfffff000
		assert !m.port.map_page(address, u64(0x103_5000_0000))
		assert m.walk(1, address) == mw_messages + u64(function) * 0x4000
	}
	mut last := u64(0)
	for {
		given := m.port.reserve(0x4000)
		if given == 0 {
			break
		}
		last = given
	}
	assert last + 0x4000 == message_address(0)
}

// The port's own doorbell is where memory is, or the port takes messages: none are sent.
fn test_a_port_that_would_take_them_itself() {
	for wrong in [[u64(0x16c), 0xf0000000], [u64(0x16c), 0xf0008000], [u64(0x16c), 0xc0000000],
		[u64(0x16c), 0xf000bff0], [u64(0x124), 0x101]] {
		mut m := new_model()
		m.disturb_address = mw_port + wrong[0]
		m.disturb_value = u32(wrong[1])
		m.port.hw.read32 = fn (context voidptr, where u64) u32 {
			mut m := unsafe { &Model(context) }
			value := model_read32(context, where)
			return if m.port.stage == .messages && where == m.disturb_address {
				m.disturb_value
			} else {
				value
			}
		}
		assert !m.port.open(), '${wrong}'
		assert m.port.stop.stage == .messages && m.port.stop.address == mw_port + wrong[0], m.told()
		assert m.violations == [], m.told()
		assert m.trace.filter(it.place == .endpoint && it.offset in [u64(0x52), 0x54, 0x58, 0x5c]).len == 0
		assert m.dma_off()
	}
	// Above 4 GiB, or where macOS has it, it takes nothing of ours.
	for wrong in [[u64(0x170), 1], [u64(0x16c), 0xfffff000], [u64(0x16c), 0xbffff000],
		[u64(0x16c), 0xf000c000]] {
		mut m := new_model()
		m.disturb_address = mw_port + wrong[0]
		m.disturb_value = u32(wrong[1])
		m.port.hw.read32 = fn (context voidptr, where u64) u32 {
			mut m := unsafe { &Model(context) }
			value := model_read32(context, where)
			return if m.port.stage == .messages && where == m.disturb_address {
				m.disturb_value
			} else {
				value
			}
		}
		assert m.port.open(), m.told()
		assert m.violations == [], m.told()
	}
}

// All 64 bits of it count: where it is, 4 GiB above a page is not the page.
fn test_a_doorbell_above_4_gib() {
	mut m := new_model()
	m.frozen[mw_port + 0x16c] = 0xf0000000
	m.frozen[mw_port + 0x170] = 1
	assert m.port.open(), m.told()
	assert m.violations == [], m.told()
	m = new_model()
	m.frozen[mw_port + 0x16c] = 0xf0000000
	assert !m.port.open()
	assert m.port.stop.address == mw_port + 0x16c
}

// Every write of it, left without effect, at each of the places it is made.
fn test_messages_that_do_not_take_end_the_cycle() {
	want := want_cycle()
	mut reference := mastering_model()
	assert reference.port.cycle()
	mut tried := 0
	for i, w in want {
		if w.place != .endpoint || w.offset !in [u64(0x52), 0x54, 0x58, 0x5c] || !w.checked
			|| reference.trace[i].old == reference.trace[i].value {
			continue
		}
		mut m := mastering_model()
		m.ignore = i
		assert !m.port.cycle(), 'write ${i}, ${w.offset:x}'
		assert m.port.stop.stage == .messages, m.told()
		assert_dead_messages(mut m)
		tried++
	}
	assert tried == 4, '${tried}'
}

fn test_messages_that_do_not_take_end_the_enumeration() {
	mut reference := running_model(true, false)
	want := want_enumeration(reference)
	assert reference.port.enumerate()
	mut tried := 0
	for i, w in want {
		if w.place != .endpoint || w.offset !in [u64(0x52), 0x54, 0x58, 0x5c]
			|| reference.trace[i].old == reference.trace[i].value {
			continue
		}
		mut m := running_model(true, false)
		m.ignore = i
		assert !m.port.enumerate(), 'write ${i}, ${w.offset:x}'
		assert m.port.stop.stage == .messages, m.told()
		assert_dead_messages(mut m)
		tried++
	}
	// Three of either function and the number of Control's.
	assert tried == 7, '${tried}'
}

// Nobody reaches memory or signals, and nothing forbidden was done.
fn assert_dead_messages(mut m Model) {
	assert !m.port.ready
	assert m.regs[mw_ecam + 4] & 7 == 0
	for function in 0 .. 3 {
		assert m.regs[function_base(function) + 4] & 4 == 0
		assert !m.signals(function)
		assert !m.send(function, 0)
	}
	assert m.violations == [], m.told()
}

fn test_a_failure_silences_all_of_them() {
	// A function that is missing, of those Control already signals beside.
	mut m := running_model(true, false)
	assert m.signals(0)
	m.regs[function_base(2)] = 0xffffffff
	assert !m.port.enumerate()
	assert_dead_messages(mut m)
	// The link there and the port in the cycle at its end.
	m = mastering_model()
	m.regs[mw_sart + 4] ^= 1
	assert !m.port.cycle()
	assert_dead_messages(mut m)
	// And a bring-up that fails in its last step.
	m = new_model()
	m.one_bit[function_base(0) + 0x50] = 0x10000
	assert !m.port.open()
	assert m.port.stop.stage == .messages
	assert_dead_messages(mut m)
}

fn test_a_restart_silences_all_of_them() {
	mut m := running_model(true, false)
	assert m.port.enumerate()
	for function in 0 .. 3 {
		assert m.port.master(function, true)
	}
	m.trace.clear()
	m.parking = true
	m.port.park()
	assert m.violations == [], m.told()
	for function in 0 .. 3 {
		assert m.trace[2 * function].offset == 0x52 && m.trace[2 * function].index == function
		assert m.trace[2 * function + 1].offset == 4 && m.trace[2 * function + 1].index == function
	}
	difference := differs(m.trace[6..], want_down())
	assert difference == '', difference
}

fn test_nobody_reaches_memory_without_them() {
	mut m := opened_model()
	m.port.function[0].signals = false
	m.trace.clear()
	assert !m.port.master(0, true)
	assert m.trace.len == 0
	m.port.function[0].signals = true
	assert m.port.master(0, true)
}

fn test_functions_that_cannot_address_a_page_or_signal_already() {
	for variant in 0 .. 3 {
		for function in 1 .. 3 {
			mut m := running_model(true, false)
			base := function_base(function)
			match variant {
				0 { m.regs[base + 0x50] = 0x000a7005 }
				1 { m.regs[base + 0x50] = 0x008b7005 }
				else { m.regs[base + 0x50] = 0x008a7009 }
			}
			assert !m.port.enumerate()
			assert m.port.stop.stage == .enumeration
			assert m.trace.filter(it.index == function && it.place == .endpoint && it.offset >= 0x50).len == 0
			assert m.regs[mw_ecam + 4] & 7 == 0 && !m.signals(0)
		}
	}
}

// What is printed on a photograph: of nobody, or before anything was opened, nothing.
fn test_the_last_message_is_asked_for() {
	mut m := new_model()
	assert m.port.last_message(0) == 0 && m.port.last_message(-1) == 0 && m.port.last_message(3) == 0
	assert m.trace.len == 0
	empty := &Port{}
	assert empty.last_message(0) == 0
	m = mastering_model()
	assert m.send(0, 0)
	m.port.close_dma()
	assert m.port.last_message(0) == 0xa5a0
}
