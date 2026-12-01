// SPDX-License-Identifier: GPL-2.0-only
// Copyright (c) 2026 Alexander Medvednikov
//
// Restarting an M5 Pro or Max and switching it off. There is no firmware call for
// either. The SMC does both when it is told to; what iBoot does next is in the power
// chip (apple/pmu), of which Linux's macsmc-reboot.c says that without its flag a
// machine that was switched off starts again. The watchdog restarts the machine too,
// and needs nobody's answer.
//
// The addresses are from iBoot's tree. A machine whose tree is not this one keeps what
// it has: PSCI, or the watchdog of the tree m1n1 writes.
@[has_globals]
module power

import aarch64.kio
import aarch64.timer
import aarch64.wdt
import apple.pmu
import apple.smc
import devcore
import devicetree
import memory

const chip_t6050 = u32(0x6050)
const queue_bytes = u64(0x4000)
// Who the power chip is on its bus.
const spmi_chips = u32(16)
const cells_end = u32(0x10)

// How long the SMC is given once it has been told, and Linux gives it 100 ms.
const smc_wait_ms = u64(1000)

__global (
	apple_power_pmu   pmu.Pmu
	apple_power_found bool
	apple_power_taken bool
)

fn refuse(reason string) bool {
	C.kprintf(c'apple-power: device tree: %.*s\n', i32(reason.len), reason.str)
	return false
}

fn compatible(node &devicetree.DTNode, value string) bool {
	list := devicetree.get_string_list(node, 'compatible') or { return false }
	defer {
		unsafe { list.free() }
	}
	for item in list {
		if item == value {
			return true
		}
	}
	return false
}

// The first register of a node, if it is of a size and where registers are.
fn window(node &devicetree.DTNode, minimum u64) ?u64 {
	regs := devicetree.get_translated_reg_ranges(node)?
	defer {
		unsafe { regs.free() }
	}
	if regs.len == 0 || regs[0].base == 0 || regs[0].base & 0xfff != 0 || regs[0].size < minimum
		|| regs[0].size > 0x100000 || regs[0].base > ~u64(0) - regs[0].size {
		return none
	}
	return regs[0].base
}

// Whether this is the machine all of this is about.
pub fn known() bool {
	return devicetree.is_available() && devicetree.is_apple_adt()
		&& devicetree.adt_chip_id() == chip_t6050
}

// The watchdog, with the clocks: nothing may be relied on yet.
pub fn find_watchdog() {
	if !known() {
		return
	}
	node := devicetree.find_node('/arm-io/wdt') or {
		refuse('no /arm-io/wdt')
		return
	}
	if !compatible(node, 'wdt,t8101') {
		refuse('/arm-io/wdt is not the watchdog expected')
		return
	}
	base := window(node, 0x20) or {
		refuse('the registers of the watchdog are not those expected')
		return
	}
	wdt.initialise(base)
}

// The primary power chip: whom it is on the bus, and where its scratchpad is.
fn find_chip(mut chip pmu.Pmu) bool {
	bus := devicetree.find_node('/arm-io/nub-spmi0') or { return refuse('no /arm-io/nub-spmi0') }
	if !compatible(bus, 'aapl,spmi') || devicetree.get_le_u32(bus, 'gen') or { u32(0) } != 4 {
		return refuse('the bus of the power chip is not the one expected')
	}
	chip.queue = window(bus, queue_bytes) or {
		return refuse('the registers of the bus of the power chip are not those expected')
	}
	for node in bus.children {
		if devicetree.get_le_u32(node, 'is-primary') or { u32(0) } != 1 {
			continue
		}
		if !compatible(node, 'pmu,spmi') || !compatible(node, 'pmu,abbey') {
			return refuse('the power chip is not the one expected')
		}
		scratch := devicetree.get_le_u32(node, 'info-leg_scrpad') or {
			return refuse('the power chip has no scratchpad')
		}
		usid := address(node) or { return refuse('the power chip has no address') }
		if usid == 0 || usid >= spmi_chips || scratch == 0 || scratch > 0x10000 - cells_end {
			return refuse('the address of the power chip is not one')
		}
		chip.usid = u8(usid)
		chip.scratch = u16(scratch)
		return true
	}
	return refuse('no primary power chip')
}

// The first of its six words. The bus has no cells of addresses, so that the loader
// takes each two words for a size and turns them round together.
fn address(node &devicetree.DTNode) ?u32 {
	reg := devicetree.get_property(node, 'reg')?
	if reg.len != 24 {
		return none
	}
	data := unsafe { &u8(reg.data) }
	return unsafe { u32(data[4]) << 24 | u32(data[5]) << 16 | u32(data[6]) << 8 | u32(data[7]) }
}

// After the SMC. Without one the power chip is nobody's business here: the machine can
// only be restarted, by the watchdog.
pub fn initialise() {
	if apple_power_taken || !known() {
		return
	}
	apple_power_taken = true
	if !smc.writable() {
		println('apple-power: no SMC; the machine can be restarted but not switched off')
		return
	}
	if !find_chip(mut &apple_power_pmu) {
		return
	}
	mapped := memory.map_mmio(apple_power_pmu.queue, queue_bytes)
	if mapped == 0 {
		return
	}
	C.kprintf(c'apple-power: power chip %u at 0x%llx, scratchpad 0x%x\n', u32(apple_power_pmu.usid),
		apple_power_pmu.queue, u32(apple_power_pmu.scratch))
	apple_power_pmu.queue = mapped
	apple_power_pmu.read32 = apple_power_read32
	apple_power_pmu.write32 = apple_power_write32
	apple_power_pmu.delay_us = apple_power_delay_us
	apple_power_found = true
	mut found := pmu.Found{}
	if !apple_power_pmu.started(mut found) {
		told()
		return
	}
	C.kprintf(c'apple-power: iBoot left stage 0x%x, %u boots and %u panics not ended\n',
		u32(found.stage), u32(found.boot_errors), u32(found.panics))
}

fn told() {
	C.kprintf(c'apple-power: the power chip: %s (0x%llx)\n', apple_power_pmu.what,
		u64(apple_power_pmu.word))
}

fn apple_power_read32(_context voidptr, address u64) u32 {
	return kio.mmin32(unsafe { &u32(address) })
}

fn apple_power_write32(_context voidptr, address u64, value u32) {
	kio.mmout32(unsafe { &u32(address) }, value)
}

fn apple_power_delay_us(_context voidptr, us u32) {
	timer.busywait_us(u64(us))
}

fn ending(off bool) {
	if apple_power_found && !apple_power_pmu.ending(off) {
		told()
	}
}

fn tell(state smc.MachineState) bool {
	if !known() || !smc.writable() {
		return false
	}
	result := smc.set_machine_state(state)
	if result != 0 {
		C.kprintf(c'apple-power: the SMC was told 0x%llx: errno %d\n', u64(state), i32(result))
	}
	return result == 0
}

// Both return if they could not. The SSD and the devices are stopped by then.
pub fn off() {
	if !known() {
		return
	}
	tell(.will_be_off)
	ending(true)
	tell(.off)
	devcore.sleep_ms(smc_wait_ms)
}

pub fn restart() {
	if !known() {
		return
	}
	tell(.will_restart)
	ending(false)
	tell(.restart)
	devcore.sleep_ms(smc_wait_ms)
}
