// SPDX-License-Identifier: GPL-2.0-only
@[has_globals]
module devcore
import pci
pub enum Bus { pci platform }
pub enum State { unbound bound failed removed }
pub struct Driver {
pub mut:
	remove_checked fn (mut Device) bool = unsafe { nil }
}
pub struct Device {
pub mut:
	bus Bus
	state State
	vendor u16
	device u16
	pci &pci.PCIDevice = unsafe { nil }
	driver &Driver = unsafe { nil }
	cleanup_pending bool
}
__global (
	fixture_device &Device = unsafe { nil }
	fixture_gate_depth u32
)
pub fn fixture_reset(device &Device) { fixture_device = device; fixture_gate_depth = 0 }
pub fn freeze_bindings() { fixture_gate_depth++ }
pub fn thaw_bindings() { assert fixture_gate_depth > 0; fixture_gate_depth-- }
pub fn device_count() int { return if fixture_device == unsafe { nil } { 0 } else { 1 } }
pub fn device_at(index int) &Device { return if index == 0 { fixture_device } else { unsafe { nil } } }
pub fn (device &Device) has_been_removed() bool { return device.state == .removed }
pub fn (device &Device) removal_pending() bool { return device.cleanup_pending || device.has_been_removed() }
pub fn fixture_mark_removed() { fixture_device.state = .removed; fixture_device.cleanup_pending = true }
