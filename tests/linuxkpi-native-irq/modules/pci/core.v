// SPDX-License-Identifier: GPL-2.0-only
module pci
pub type TopologyRead = fn (u32, u16, u8) (u32, int)
pub const topology_ok = 0
pub const topology_invalid = -22
pub const topology_cycle = -40
pub const topology_io_error = -5
pub const topology_malformed = -71
pub struct PCIDevice {
pub:
	bus u8
	slot u8
	function u8
	header_type u8
}
