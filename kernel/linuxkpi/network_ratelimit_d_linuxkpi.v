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

// The genuine const format type and independent C identifier are declared
// by the header. Its assembler name is the existing native printk service.
@[typedef]
struct C.vnr_const_char {}
fn C.vinix_linuxkpi_network_ratelimit_printk(&C.vnr_const_char, ...voidptr) i32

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
		C.vinix_linuxkpi_network_ratelimit_printk(
			unsafe { &C.vnr_const_char(c'\x01\x34net_ratelimit: %u callbacks suppressed\n') },
			decision.suppressed)
	}
	return if decision.allowed { i32(1) } else { i32(0) }
}
