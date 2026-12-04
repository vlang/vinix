// SPDX-License-Identifier: GPL-2.0-only
// Original Linux statistics and queue timestamp interfaces. The caller owns
// a live net_device; driver callbacks retain their original signatures.
@[translated]
module networkheadercore

#include "linuxkpi_network_net_v_contract.h"

struct C.rtnl_link_stats64 {}
struct C.net_device_stats {}

fn C.__atomic_load_n(&uint, i32) uint

fn network_copy_legacy_stats(destination &C.rtnl_link_stats64, source &C.net_device_stats) {
	// Linux's legacy counters are consecutive atomic_long_t unions. Read each
	// counter once, rather than tearing a concurrently updated counter.
	input := unsafe { &uint(source) }
	output := unsafe { &u64(destination) }
	count := sizeof(C.net_device_stats) / sizeof(uint)
	unsafe {
		C.memset(destination, 0, sizeof(C.rtnl_link_stats64))
		for i := uint(0); i < count; i++ {
			output[i] = u64(C.__atomic_load_n(input + i, 0))
		}
	}
}

@[export: 'dev_get_stats']
pub fn dev_get_stats(dev &C.net_device, storage &C.rtnl_link_stats64) &C.rtnl_link_stats64 {
	net_require(dev != unsafe { nil } && storage != unsafe { nil }
		&& dev.netdev_ops != unsafe { nil })
	// The profile never allocates Linux per-CPU core_stats. Do not silently
	// omit foreign accounting if a future caller violates that contract.
	net_require(dev.core_stats == unsafe { nil })
	if dev.netdev_ops.ndo_get_stats64 != unsafe { nil } {
		C.memset(storage, 0, sizeof(C.rtnl_link_stats64))
		dev.netdev_ops.ndo_get_stats64(dev, storage)
	} else if dev.netdev_ops.ndo_get_stats != unsafe { nil } {
		source := dev.netdev_ops.ndo_get_stats(dev)
		net_require(source != unsafe { nil })
		network_copy_legacy_stats(storage, source)
	} else {
		network_copy_legacy_stats(storage, &dev.stats)
	}
	return storage
}

@[export: 'dev_trans_start']
pub fn dev_trans_start(dev &C.net_device) uint {
	net_require(dev != unsafe { nil } && dev._tx != unsafe { nil } && dev.num_tx_queues != 0)
	mut latest := unsafe { C.__atomic_load_n(&dev._tx[0].trans_start, 0) }
	for i := u32(1); i < dev.num_tx_queues; i++ {
		value := unsafe { C.__atomic_load_n(&dev._tx[i].trans_start, 0) }
		// Preserve Linux time_after(), including unsigned jiffies rollover.
		if value != 0 && i64(latest - value) < 0 { latest = value }
	}
	return latest
}
