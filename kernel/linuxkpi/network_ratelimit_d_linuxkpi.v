// SPDX-License-Identifier: GPL-2.0-only
// Linux net_ratelimit's default 5-second / 10-message policy, using the native
// monotonic clock. A contended IRQ-save try-lock suppresses without waiting.
@[has_globals]
@[translated]
module linuxkpi

import klock
import linuxkpi.networkcore
import time

#include "linuxkpi_network_ratelimit_native.h"

// The included C declaration owns the const format-pointer ABI. Translated
// interop suppresses a conflicting synthesized non-const C prototype.
fn C._printk(&char, ...) i32

__global (
	network_rate_lock klock.Lock
	network_rate_state networkcore.RateLimiter
)

@[export: 'net_ratelimit']
fn network_ratelimit() i32 {
	if !network_rate_lock.test_and_acquire() { return 0 }
	decision := network_rate_state.admit(time.monotonic_ns(), 5000000000, 10)
	network_rate_lock.release()
	// The native printk service queues without sleeping. Emit after releasing
	// the rate lock, so formatting and logger locks cannot invert its order.
	if decision.suppressed != 0 {
		C._printk(c'\x01\x34net_ratelimit: %u callbacks suppressed\n', decision.suppressed)
	}
	return if decision.allowed { i32(1) } else { i32(0) }
}
