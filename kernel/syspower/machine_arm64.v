// SPDX-License-Identifier: GPL-2.0-or-later
// Copyright (c) 2026 Alexander Medvednikov
module syspower

import aarch64.cpu
import aarch64.wdt
import apple.power

// An M5 started by iBoot alone: the SMC does what it is told, and the watchdog
// restarts the machine if it does not. False where there is firmware to ask, which
// the machine itself has none of: the instruction for that is an exception there.
fn machine_transition(action Action) bool {
	if !power.known() {
		return false
	}
	if action == .restart {
		power.restart()
		wdt.restart()
	} else {
		power.off()
	}
	return cpu.on_apple_hardware()
}
