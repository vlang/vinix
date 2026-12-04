// SPDX-License-Identifier: GPL-2.0-only
module linuxkpi
#include "linuxkpi_network_native_abi.h"

@[export: 'vinix_linuxkpi_network_backing_drained']
fn network_backing_drained(epoch u64) bool {
	network_port_lock.acquire()
	defer { network_port_lock.release() }
	if network_port.epoch != epoch || network_port.phase != .closing
		|| network_port.count != 0 || network_port.tx_running || network_port.io_running != 0 { return false }
	stats := network_packets.stats()
	return stats.live_packets == 0 && stats.pins == 0
}
