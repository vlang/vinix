// SPDX-License-Identifier: GPL-2.0-only
// Copyright (c) 2026 Alexander Medvednikov
//
// What the functions are given to reach, walked by the model's own DART.
module port

const test_ram = u64(0x103_5000_0000)

fn give(mut m Model, size u64, physical u64) u64 {
	address := m.port.reserve(size)
	if address == 0 {
		return 0
	}
	for offset := u64(0); offset < size; offset += 0x4000 {
		assert m.port.map_page(address + offset, physical + offset), m.told()
	}
	return address
}

fn assert_mapped(mut m Model, stream int, address u64, size u64, physical u64) {
	for offset := u64(0); offset < size; offset += 0x4000 {
		assert m.walk(stream, address + offset) == physical + offset, '${address + offset:x}'
		assert m.walk(stream, address + offset + 0x3ffc) == physical + offset + 0x3ffc
	}
}

fn test_memory_is_where_it_is_said_to_be_for_every_function() {
	mut m := running_model(true, false)
	assert m.port.enumerate()
	mut physical := test_ram
	mut given := [][]u64{}
	for size in [u64(0x4000), 0x2000000, 0x8000, 0x2c00000, 0x4000, 0x3ffc000, 0x10000] {
		address := give(mut m, size, physical)
		assert address != 0
		// Below 4 GiB, off the BARs' window and the address MSIs are told by.
		assert address >= 0xc0000000 && address + size <= 0xf0000000
		// Aligned as Linux aligns, up to what it aligns the largest to.
		mut power := u64(0x4000)
		for power < size && power < 0x4000000 {
			power *= 2
		}
		assert address % power == 0
		for other in given {
			assert address + size <= other[0] || address >= other[0] + other[1]
		}
		given << [address, size, physical]
		physical += size + 0x40000
	}
	assert m.port.publish()
	for stream in 1 .. 4 {
		for entry in given {
			assert_mapped(mut m, stream, entry[0], entry[1], entry[2])
		}
	}
	assert m.violations == [], m.told()
}

fn test_nothing_else_is_reached() {
	mut m := running_model(true, false)
	address := give(mut m, 0x8000, test_ram)
	assert m.port.publish()
	assert m.walk(1, address) == test_ram
	for spot in [u64(0), 0x4000, 0x80000000, 0x84000000, 0xbfffc000, address - 0x4000,
		address + 0x8000, address + 0x2000000, 0xf000c000, 0xf1000000, 0xfffff000,
		address + (u64(1) << 36), address + (u64(1) << 41), test_ram] {
		assert m.walk(1, spot) == 0, '${spot:x}'
	}
	// Nor by a function that is not there yet, nor by the streams of nobody.
	for stream in [0, 2, 3, 4, 16, 17, 18] {
		assert m.walk(stream, address) == 0
	}
	assert m.violations == [], m.told()
}

fn test_each_publication_is_flushed_for_those_who_translate() {
	mut m := running_model(true, false)
	m.flushed.clear()
	m.barriers = 0
	give(mut m, 0x4000, test_ram)
	assert m.flushed.len == 0
	assert m.port.publish()
	assert m.flushed == [u32(1)] && m.barriers > 0
	assert m.port.enumerate()
	m.flushed.clear()
	give(mut m, 0x4000, test_ram + 0x10000)
	assert m.port.publish()
	assert m.flushed == [u32(1), 2, 3]
	assert m.violations == [], m.told()
}

fn test_addresses_run_out_without_harm() {
	mut m := running_model(true, false)
	mut total := u64(0)
	for {
		address := m.port.reserve(0x4000000)
		if address == 0 {
			break
		}
		assert m.port.map_page(address, test_ram + total)
		total += 0x4000000
	}
	assert total == 0x30000000
	assert m.port.reserve(0x4000) == 0
	assert m.port.reserve(0) == 0
	assert m.port.reserve(0x30000001) == 0
	assert m.port.reserve(~u64(0)) == 0
}

// The whole of the window, in the memory the board is asked for and no more.
fn test_the_tables_suffice() {
	mut m := running_model(true, false)
	assert table_pages == 27
	for address := u64(0xc0000000); address < 0xf0000000; address += 0x4000 {
		assert m.port.map_page(address, test_ram + address)
	}
	assert m.port.publish()
	for address := u64(0xc0000000); address < 0xf0000000; address += 0x1ffc000 {
		assert m.walk(1, address) == test_ram + address
	}
	assert m.violations == [], m.told()
}

fn test_pages_that_may_not_be_mapped() {
	mut m := running_model(true, false)
	address := m.port.reserve(0x8000)
	assert m.port.map_page(address, test_ram)
	// Twice, off a page, outside of the addresses, or beyond what the DART can say.
	assert !m.port.map_page(address, test_ram + 0x4000)
	assert !m.port.map_page(address + 0x1000, test_ram)
	assert !m.port.map_page(address + 0x4000, test_ram + 0x1000)
	assert !m.port.map_page(0, test_ram)
	assert !m.port.map_page(0xbfffc000, test_ram)
	for behind in [u64(0xf0000000), 0xf000c000, 0xf1000000, 0xf2000000, 0xfffff000] {
		assert !m.port.map_page(behind & ~u64(0x3fff), test_ram)
	}
	assert !m.port.map_page(address + 0x4000, u64(1) << 42)
	assert m.port.map_page(address + 0x4000, (u64(1) << 42) - 0x4000)
	assert m.port.publish()
	assert m.walk(1, address) == test_ram
	assert m.walk(1, address + 0x4000) == (u64(1) << 42) - 0x4000
}

fn test_three_levels_and_older_darts() {
	for variant in 0 .. 3 {
		mut m := new_model()
		// 36 bits of addresses, as before the T6020; or version 2.0 or 2.2.
		m.regs[mw_dart + 8] = [u32(0x2a240204), 0x2a2a0200, 0x2a2a0202][variant]
		if variant == 1 {
			m.regs[mw_dart + 0x210] = 0
		}
		assert m.port.open(), m.told()
		assert m.violations == [], m.told()
		assert m.port.dart_levels() == if variant == 0 { 3 } else { 4 }
		attach := m.trace.filter(it.place == .dart)
		difference := differs(attach[attach.len - 3..attach.len - 1], want_attach(0, if variant == 0 {
			3
		} else {
			4
		})[..2])
		assert difference == '', difference
		assert attach.last().value == if variant == 1 { u32(0x101) } else { u32(0x8101) }
		address := give(mut m, 0x2008000, test_ram)
		assert m.port.publish()
		assert_mapped(mut m, 1, address, 0x2008000, test_ram)
		assert m.violations == [], m.told()
		// Version 2.0 has none of the registers the newer ones keep faults in.
		assert m.trace.filter(it.place == .dart && it.offset == 0x4000).len == if variant == 1 {
			0
		} else {
			1
		}
	}
}

fn test_a_dart_that_is_not_one() {
	for variant in 0 .. 9 {
		mut m := new_model()
		match variant {
			0 { m.regs[mw_dart + 0x00] = 0x0c000000 } // 4 KiB pages
			1 { m.regs[mw_dart + 0x00] = 0 }
			2 { m.regs[mw_dart + 0x08] = 0 }
			3 { m.regs[mw_dart + 0x08] = 0x1f2a0204 }
			4 { m.regs[mw_dart + 0x08] = 0x301f0204 }
			5 { m.regs[mw_dart + 0x0c] = 0 }
			6 { m.regs[mw_dart + 0x0c] = 3 }
			7 { m.regs[mw_dart + 0x0c] = 0x1ff }
			else { m.port.board.dart_span = 0x8400 }
		}
		assert !m.port.open(), '${variant}'
		assert m.port.stop.stage == .translation, '${variant} ${m.told()}'
		assert m.trace.filter(it.place == .dart).len == 0
		assert m.violations == [], m.told()
		assert m.dma_off()
	}
}

fn test_a_dart_that_hangs() {
	mut m := new_model()
	m.port.hw.read32 = fn (context voidptr, address u64) u32 {
		value := model_read32(context, address)
		return if address == 0x1b_0000_0080 { u32(0x80000000) } else { value }
	}
	start := m.clock
	assert !m.port.open()
	assert m.port.stop.stage == .translation
	assert m.clock - start < 1_000_000
	assert m.regs[mw_ecam + 4] & 7 == 0
	assert m.trace.filter(it.place == .dart && it.offset == 0x80).len == 0
}

fn test_what_was_refused_is_told() {
	mut m := running_model(true, false)
	assert !m.port.fault(0).refused
	m.regs[mw_dart + 0x4000] = 2
	m.regs[mw_dart + 0x8040] = 0x103
	m.regs[mw_dart + 0x8048] = 0x1000
	m.regs[mw_dart + 0x804c] = 0x1
	fault := m.port.fault(0)
	assert fault.refused && fault.status == 0x103 && fault.address == 0x100001000
	assert !m.port.fault(1).refused && !m.port.fault(3).refused && !m.port.fault(-1).refused
	assert m.trace.len == 0
}
