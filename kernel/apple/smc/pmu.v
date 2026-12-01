// SPDX-License-Identifier: GPL-2.0-only
// Copyright (c) 2026 Alexander Medvednikov
module smc

import aarch64.kio
import aarch64.timer
import devicetree
import memory

// The t8103 SPMI controller and Sera PMU described by Linux's t8103.dtsi.
// Only the single-byte long read/write commands are needed here.
const spmi_rx_empty = u32(1) << 24
const spmi_read = u32(0x38)
const spmi_write = u32(0x30)
const sera_sid = u32(0xf)
const sera_boot_stage = u32(0x9f01)
const sera_shutdown = u32(0x9f0f)
const sera_stay_off = u8(1) << 3

struct Pmu {
	base      u64
	simulated bool
mut:
	failed bool
}

fn probe_pmu() Pmu {
	$if applesmc_selftest ? {
		return Pmu{ simulated: selftest_pmu_enabled() }
	}
	controller := devicetree.find_compatible('apple,t8103-spmi') or { return Pmu{} }
	pmic := devicetree.find_compatible('apple,sera-pmic') or { return Pmu{} }
	if !enabled(controller) || !enabled(pmic) || pmic.parent != controller {
		return Pmu{}
	}
	address := devicetree.get_u32_array(pmic, 'reg') or { return Pmu{} }
	defer { unsafe { address.free() } }
	if address.len != 2 || address[0] != sera_sid || address[1] != 0 {
		return Pmu{}
	}
	ranges := devicetree.get_translated_reg_ranges(controller) or { return Pmu{} }
	defer { unsafe { ranges.free() } }
	if ranges.len != 1 || ranges[0].base == 0 || ranges[0].size < 12
		|| ranges[0].base > ~u64(0) - 11 || ranges[0].base & 3 != 0 {
		return Pmu{}
	}
	return Pmu{ base: memory.map_mmio(ranges[0].base, 12) }
}

fn (pmu Pmu) present() bool {
	return pmu.base != 0 || pmu.simulated
}

fn (pmu Pmu) command(word u32) {
	$if applesmc_selftest ? {
		selftest_pmu_command(word)
		return
	}
	kio.mmout32(unsafe { &u32(pmu.base + 4) }, word)
}

fn (mut pmu Pmu) response() ?u32 {
	$if applesmc_selftest ? {
		return selftest_pmu_response()
	}
	for _ in 0 .. 50 {
		if kio.mmin32(unsafe { &u32(pmu.base) }) & spmi_rx_empty == 0 {
			return kio.mmin32(unsafe { &u32(pmu.base + 8) })
		}
		timer.busywait_us(1000)
	}
	// A late reply could otherwise be mistaken for the next command's.
	pmu.failed = true
	return none
}

fn (mut pmu Pmu) read_byte(register u32) ?u8 {
	if pmu.failed {
		return none
	}
	pmu.command((register << 16) | (1 << 15) | (sera_sid << 8) | spmi_read)
	// The first FIFO word is status. The next carries the byte read.
	_ := pmu.response()?
	return u8(pmu.response()?)
}

fn (mut pmu Pmu) write_byte(register u32, value u8) bool {
	if pmu.failed {
		return false
	}
	pmu.command((register << 16) | (1 << 15) | (sera_sid << 8) | spmi_write)
	pmu.command(u32(value))
	_ := pmu.response() or { return false }
	return (pmu.read_byte(register) or { return false }) == value
}
