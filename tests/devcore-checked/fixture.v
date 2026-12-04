// SPDX-License-Identifier: GPL-2.0-only
@[has_globals]
module devcore

// Only environmental dependencies are modeled. core.v is copied unchanged
// from the kernel by run.v, so the binding/cleanup code under test is real.
#flag -Dkprintf=printf
#include <stdio.h>
fn C.kprintf(&char, ...voidptr) i32

struct FixtureHooks {
mut:
	dma_release fn (mut dev Device) u64 = unsafe { nil }
	dma_block fn (mut dev Device) = unsafe { nil }
}

__global (
	devcore_hooks FixtureHooks
	fixture_probe_ok bool
	fixture_release_ok bool
	fixture_probe_calls int
	fixture_checked_calls int
	fixture_legacy_calls int
	fixture_dma_releases int
	fixture_dma_blocks int
	fixture_binding_live bool
	fixture_checked_saw_binding bool
	fixture_shutdown_calls int
	fixture_guard_calls int
	fixture_guard_after_shutdown int
	fixture_shutdown_ready bool
)

fn publish_driver(_driver &Driver) {}
fn publish_device(mut dev Device) { dev.published = true }
fn unpublish_device(mut dev Device) { dev.published = false }
fn publish_binding(_dev &Device) { fixture_binding_live = true }
fn unpublish_binding(_dev &Device) { fixture_binding_live = false }
fn forget_work(_dev &Device) {}
fn pci_wake_all() {}
fn report_failure(mut _dev Device, _reason string) {}

fn fixture_release_dma(mut dev Device) u64 {
	fixture_dma_releases++
	dev.dma = unsafe { nil }
	return 0
}

fn fixture_block_dma(mut _dev Device) { fixture_dma_blocks++ }

fn fixture_matches(_dev &Device) bool { return true }

fn fixture_probe(mut dev Device) bool {
	fixture_probe_calls++
	dev.driver_data = voidptr(0x1234)
	dev.dma = voidptr(0x5678)
	return fixture_probe_ok
}

fn fixture_checked(mut dev Device) bool {
	fixture_checked_calls++
	fixture_checked_saw_binding = fixture_binding_live
	assert dev.driver_data == voidptr(0x1234)
	assert dev.dma == voidptr(0x5678)
	if !fixture_release_ok { return false }
	dev.driver_data = unsafe { nil }
	return true
}

fn fixture_legacy(mut dev Device) {
	fixture_legacy_calls++
	// Keep the existing void-remove publication order.
	assert !fixture_binding_live
	dev.driver_data = unsafe { nil }
}

fn fixture_reset() {
	devcore_drivers = [max_drivers]Driver{}
	devcore_driver_count = 0
	devcore_devices = [max_devices]&Device{}
	devcore_device_count = 0
	devcore_gate_owner = 0
	devcore_gate_depth = 0
	devcore_hooks = FixtureHooks{
		dma_release: fixture_release_dma
		dma_block: fixture_block_dma
	}
	fixture_probe_ok = true
	fixture_release_ok = true
	fixture_probe_calls = 0
	fixture_checked_calls = 0
	fixture_legacy_calls = 0
	fixture_dma_releases = 0
	fixture_dma_blocks = 0
	fixture_binding_live = false
	fixture_checked_saw_binding = false
	fixture_shutdown_calls = 0
	fixture_guard_calls = 0
	fixture_guard_after_shutdown = 0
	fixture_shutdown_ready = true
}

fn fixture_driver(checked bool) &Driver {
	mut driver := Driver{
		name: 'fixture'
		bus: .pci
		matches: fixture_matches
		probe: fixture_probe
		remove: fixture_legacy
	}
	if checked { driver.remove_checked = fixture_checked }
	return register_driver(driver) or { panic('fixture driver registration failed') }
}

fn fixture_device() &Device {
	mut dev := new_device(.pci, '0000:00:01.0')
	assert add(mut dev)
	return dev
}

// Only for records intentionally pinned by the physical-removal tests. These
// tests have no actual DMA or callbacks, so fixture teardown can reclaim them.
fn fixture_dispose_pin(mut dev Device) {
	assert dev.state == .removed
	unsafe {
		dev.name.free()
		dev.sysfs_path.free()
		free(dev)
	}
}

fn fixture_shutdown(mut _dev Device) { fixture_shutdown_calls++ }
fn fixture_shutdown_complete() bool {
	fixture_guard_calls++
	fixture_guard_after_shutdown = fixture_shutdown_calls
	return fixture_shutdown_ready
}
