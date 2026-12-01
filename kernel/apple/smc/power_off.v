// SPDX-License-Identifier: GPL-2.0-only
// Copyright (c) 2026 Alexander Medvednikov
module smc

import apple.smc.core as smccore
import devcore
import katomic

const power_off_requested = u32(1)
const power_off_started = u32(2)
const power_off_done = u32(3)
const mbse_offw = u32(0x6f666677)
const mbse_off1 = u32(0x6f666631)

// Called only after storage and the devices have shut down. All mailbox and
// PMU traffic still runs on the worker, with bounded firmware exchanges.
pub fn power_off() {
	mut class := smc_class
	if class == unsafe { nil } || !class.pmu.present() {
		if class == unsafe { nil } || !class.simulated {
			print('apple-smc: power off unavailable (SMC or t8103 PMU missing)\n')
		}
		return
	}
	if katomic.load(&class.ended) == 0 {
		katomic.store(mut &class.power_off_state, power_off_requested)
		for _ in 0 .. 500 {
			if katomic.load(&class.power_off_state) == power_off_done {
				return
			}
			if katomic.load(&class.ended) != 0 {
				break
			}
			devcore.sleep_ms(10)
		}
		// Cancel a request that never reached the worker.
		katomic.cas(mut &class.power_off_state, power_off_requested, u32(0))
	}
	print('apple-smc: power off worker did not finish\n')
}

fn write_power_event(state voidptr, value u32) bool {
	// MBSE is a u32: the four-character action is sent least significant byte first.
	bytes := [u8(value), u8(value >> 8), u8(value >> 16), u8(value >> 24)]!
	result := smccore.vinix_smc_write_key(state, smccore.key_mbse, 4, &bytes[0])
	if result != 0 {
		C.kprintf(c'apple-smc: MBSE power command 0x%08x failed: %s\n', value, smccore.vinix_smc_error(result))
	}
	return result == 0
}

fn (class &Class) issue_power_off(state voidptr) {
	if !write_power_event(state, mbse_offw) {
		return
	}
	mut pmu := class.pmu
	if !pmu.write_byte(sera_boot_stage, 0) {
		print('apple-smc: PMU did not accept the clean boot stage\n')
		return
	}
	previous := pmu.read_byte(sera_shutdown) or {
		print('apple-smc: could not read PMU shutdown flag\n')
		return
	}
	if !pmu.write_byte(sera_shutdown, previous | sera_stay_off) {
		print('apple-smc: PMU did not accept the shutdown flag\n')
		if !pmu.write_byte(sera_shutdown, previous) {
			print('apple-smc: could not restore PMU shutdown flag\n')
		}
		return
	}
	if write_power_event(state, mbse_off1) {
		devcore.sleep_ms(100)
		print('apple-smc: system still running after MBSE off1\n')
		return
	}
	// A lost reply leaves the outcome uncertain. Firmware may still use
	// the flag, so only restore it after a definitive failure.
	if smccore.vinix_smc_failure(state) == 0 && !pmu.write_byte(sera_shutdown, previous) {
		print('apple-smc: could not restore PMU shutdown flag\n')
	}
}
