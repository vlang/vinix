// SPDX-License-Identifier: GPL-2.0-or-later
@[has_globals]
module security

import klock
import krandom

__global (
	boot_identity_lock klock.Lock
	boot_identity_bytes [16]u8
	boot_identity_ready bool
)

// The system boot UUID identifies a sequence domain. It is public and does
// not need an entropy-backed secret when only the boot RNG is available.
pub fn boot_identity() ?[16]u8 {
	boot_identity_lock.acquire()
	defer { boot_identity_lock.release() }
	if !boot_identity_ready {
		if !krandom.fill(unsafe { &boot_identity_bytes[0] }, 16, true) { return none }
		boot_identity_bytes[6] = (boot_identity_bytes[6] & 0x0f) | 0x40
		boot_identity_bytes[8] = (boot_identity_bytes[8] & 0x3f) | 0x80
		boot_identity_ready = true
	}
	return boot_identity_bytes
}
