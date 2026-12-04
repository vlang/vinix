// SPDX-License-Identifier: GPL-2.0-only
// RSS uses one real CSPRNG key for the boot lifetime, as Linux's
// netdev_rss_key_fill does. No key is published before all bytes are seeded.
@[has_globals]
module linuxkpi

import klock
import krandom

#include "linuxkpi_network_native_abi.h"

__global (
	network_rss_lock klock.Lock
	network_rss_key [52]u8
	network_rss_seeded bool
)

// Admission happens before alloc_netdev publishes its epoch. Secure readiness
// is monotonic in krandom; fill cannot later fall back to timer-only output.
@[export: 'vinix_linuxkpi_network_random_ready']
fn network_random_ready() bool {
	return krandom.is_ready()
}

@[export: 'vinix_linuxkpi_network_rss_key_fill']
fn network_rss_key_fill(buffer voidptr, length u32) bool {
	if length > 52 || (length != 0 && buffer == unsafe { nil }) { return false }
	network_rss_lock.acquire()
	defer { network_rss_lock.release() }
	if !network_rss_seeded {
		if !krandom.fill(unsafe { &network_rss_key[0] }, 52, false) { return false }
		network_rss_seeded = true
	}
	if length != 0 { unsafe { C.memcpy(buffer, &network_rss_key[0], length) } }
	return true
}
