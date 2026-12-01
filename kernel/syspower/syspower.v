// SPDX-License-Identifier: GPL-2.0-or-later
// Copyright (c) 2026 Alexander Medvednikov
//
// Turning the machine off, and restarting it.
//
// reboot(2) used to flush the page cache and call firmware. The devices were
// never told: a disk kept the last writes in its own cache when the power
// went, a network card carried on writing received frames into memory the
// next kernel was already using, and a restart handed firmware controllers
// that were still running. The order here is the one every transition takes:
//
//  1. the filesystems' cached writes go to their devices, and a failure
//     refuses the transition rather than completing it with data lost;
//  2. every device is shut down through the device core, last added first:
//     a disk's cache is flushed and the disk told to stop, DMA and interrupts
//     are switched off;
//  3. firmware is asked for the transition, and if it does not take the
//     machine away, the platform's fallbacks are tried in turn.
//
// A halt stops at step 2: the machine is left quiet, with nothing more to
// lose, for whoever is going to cut the power.
@[has_globals]
module syspower

import devcore
import katomic
import pagecache

pub enum Action {
	power_off
	restart
	halt
}

const transition_idle = u32(0)
const transition_sleep = u32(1)
const transition_shutdown = u32(2)

// Sleep and shutdown both take exclusive ownership of the devices.
__global syspower_transition u32

pub fn action_name(action Action) string {
	return match action {
		.power_off { 'power off' }
		.restart { 'restart' }
		.halt { 'halt' }
	}
}

// Carry out `action`. Returns only if it could not be done: false with
// nothing changed when cached writes could not be flushed, false with the
// devices already stopped when firmware would not let go of the machine.
pub fn transition(action Action) bool {
	// Wait for the active transition before flushing. Suspend to disk holds
	// ownership through the power-off at the end of its own sequence.
	for !katomic.cas(mut &syspower_transition, transition_idle, transition_shutdown) {
		devcore.sleep_ms(100)
	}
	defer { katomic.store(mut &syspower_transition, transition_idle) }
	// Nothing leaves the machine with unwritten data: a failed flush refuses
	// the transition rather than completing it.
	if !pagecache.sync_all() {
		return false
	}
	return carry_out(action)
}

// The transition without the flush: steps 2 and 3. For transition(), and for
// a suspend to disk, which has flushed the filesystems before taking its
// memory image. Both callers already own the transition.
fn carry_out(action Action) bool {
	if !platform_prepare() {
		return false
	}
	name := action_name(action)
	C.kprintf(c'syspower: %.*s: stopping devices\n', i32(name.len), name.str)
	devcore.shutdown_all()
	match action {
		.power_off {
			if !machine_transition(action) {
				platform_power_off()
			}
		}
		.restart {
			if !machine_transition(action) {
				platform_restart()
			}
		}
		.halt {}
	}
	if action == .halt {
		print('syspower: halted; it is now safe to turn the machine off\n')
	} else {
		C.kprintf(c'syspower: firmware did not %.*s the machine; halted with devices stopped\n',
			i32(name.len), name.str)
	}
	platform_halt()
	return false
}
