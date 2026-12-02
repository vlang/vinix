// SPDX-License-Identifier: GPL-2.0-or-later
module networkinterfaces

$if !linux {
	pub fn read() !Inventory {
		return error('the network interface inventory is available on Vinix')
	}

	pub fn read_routes() !RouteInventory {
		return error('the network route inventory is available on Vinix')
	}
}
