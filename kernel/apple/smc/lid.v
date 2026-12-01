// SPDX-License-Identifier: GPL-2.0-only
// Copyright (c) 2026 Alexander Medvednikov
@[has_globals]
module smc

import apple.smc.core as smccore
import devcore

__global (
	smc_lid_found   fn (bool) = unsafe { nil }
	smc_lid_changed fn (bool) = unsafe { nil }
	smc_lid_lost    fn () = unsafe { nil }
)

// Install the system power policy before probing the SMC.
pub fn configure_lid(found fn (bool), changed fn (bool), lost fn ()) {
	smc_lid_found = found
	smc_lid_changed = changed
	smc_lid_lost = lost
}

fn (mut class Class) probe_lid(state voidptr) {
	if (devcore.boot_option('vinix.apple_lid=') or { '' }) != '1' || smc_lid_found == unsafe { nil } {
		return
	}
	mut value := u8(0)
	if smccore.vinix_smc_read_key(state, smccore.key_msld, 1, &value) == 0 && value <= 1 {
		class.lid_poll = true
		class.lid_known = true
		class.lid_closed = value == 1
		smc_lid_found(class.lid_closed)
		print('apple-smc: lid polling enabled\n')
	}
}

// Only this read continues while the telemetry worker is parked. The same
// worker owns the mailbox before, during and after suspend to idle.
fn (mut class Class) poll_lid(state voidptr) {
	if !class.lid_poll {
		return
	}
	mut value := u8(0)
	if smccore.vinix_smc_read_key(state, smccore.key_msld, 1, &value) != 0 || value > 1 {
		if class.lid_known {
			class.lid_errors++
			if class.lid_errors >= 3 {
				class.lose_lid()
			}
		}
		return
	}
	class.lid_errors = 0
	closed := value == 1
	if !class.lid_known {
		class.lid_known = true
		smc_lid_found(closed)
	} else if closed != class.lid_closed {
		smc_lid_changed(closed)
	}
	class.lid_closed = closed
}

fn (mut class Class) lose_lid() {
	if class.lid_known {
		class.lid_known = false
		smc_lid_lost()
	}
}
