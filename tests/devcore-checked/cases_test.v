// SPDX-License-Identifier: GPL-2.0-only
module devcore

fn test_failed_probe_retains_ownership_until_checked_cleanup_succeeds() {
	fixture_reset()
	fixture_probe_ok = false
	fixture_release_ok = false
	mut driver := fixture_driver(true)
	mut dev := fixture_device()
	assert fixture_probe_calls == 1
	assert fixture_checked_calls == 1
	assert fixture_legacy_calls == 0
	assert fixture_dma_releases == 0
	assert dev.state == .failed
	assert dev.cleanup_pending
	assert dev.removal_pending()
	assert !dev.has_been_removed()
	assert voidptr(dev.driver) == voidptr(driver)
	assert dev.driver_data == voidptr(0x1234)
	assert dev.dma == voidptr(0x5678)
	assert driver.bound == 1
	assert fixture_binding_live
	assert !bind(mut dev, 'fixture')
	assert !claim(mut dev, mut driver)
	assert fixture_probe_calls == 1
	assert !unbind(mut dev)
	assert driver.bound == 1
	assert fixture_dma_releases == 0
	assert dev.driver_data == voidptr(0x1234)

	fixture_release_ok = true
	assert unbind(mut dev)
	assert fixture_dma_releases == 1
	assert fixture_legacy_calls == 0
	assert driver.bound == 0
	assert dev.state == .unbound
	assert !dev.cleanup_pending
	assert !dev.removal_pending()
	assert dev.driver == unsafe { nil }
	assert dev.driver_data == unsafe { nil }
	assert dev.dma == unsafe { nil }
	assert !fixture_binding_live
	assert remove(mut dev)
	assert device_count() == 0
}

fn test_failed_unbind_keeps_bound_context_and_retry_does_not_double_release() {
	fixture_reset()
	mut driver := fixture_driver(true)
	mut dev := fixture_device()
	assert dev.state == .bound
	assert !dev.removal_pending()
	fixture_release_ok = false
	assert !unbind(mut dev)
	assert fixture_checked_saw_binding
	assert fixture_binding_live
	assert dev.state == .bound
	assert dev.cleanup_pending
	assert dev.removal_pending()
	assert voidptr(dev.driver) == voidptr(driver)
	assert driver.bound == 1
	assert fixture_dma_releases == 0
	assert !bind(mut dev, 'fixture')

	fixture_release_ok = true
	assert unbind(mut dev)
	assert !unbind(mut dev)
	assert fixture_checked_calls == 2
	assert fixture_dma_releases == 1
	assert fixture_legacy_calls == 0
	assert driver.bound == 0
	assert !dev.removal_pending()
	assert remove(mut dev)
}

fn test_successful_failed_probe_cleanup_releases_the_domain_and_allows_rebind() {
	fixture_reset()
	fixture_probe_ok = false
	mut driver := fixture_driver(true)
	mut dev := fixture_device()
	assert dev.state == .unbound
	assert dev.driver == unsafe { nil }
	assert driver.bound == 0
	assert fixture_checked_calls == 1
	assert fixture_dma_releases == 1
	assert !dev.removal_pending()
	fixture_probe_ok = true
	assert bind(mut dev, 'fixture')
	assert fixture_probe_calls == 2
	assert dev.state == .bound
	assert driver.bound == 1
	assert remove(mut dev)
	assert fixture_checked_calls == 2
	assert fixture_dma_releases == 2
	assert driver.bound == 0
}

fn test_legacy_void_removal_and_failed_probe_keep_their_original_path() {
	fixture_reset()
	mut driver := fixture_driver(false)
	mut dev := fixture_device()
	assert unbind(mut dev)
	assert fixture_legacy_calls == 1
	assert fixture_checked_calls == 0
	assert fixture_dma_releases == 1
	assert driver.bound == 0
	fixture_probe_ok = false
	assert !bind(mut dev, 'fixture')
	assert dev.state == .unbound
	assert dev.driver == unsafe { nil }
	assert fixture_legacy_calls == 1
	assert fixture_checked_calls == 0
	assert fixture_dma_releases == 2
	assert !dev.removal_pending()
	assert remove(mut dev)
}

fn test_physical_removal_pins_failed_owner_and_parent_and_never_frees_on_retry() {
	fixture_reset()
	fixture_release_ok = false
	mut driver := fixture_driver(true)
	mut parent := new_device(.platform, 'fixture-parent')
	assert add(mut parent)
	mut dev := new_device(.pci, '0000:00:01.0')
	dev.parent = parent
	assert add(mut dev)
	assert driver.bound == 1
	assert !remove(mut parent)
	assert dev.state == .removed
	assert parent.state == .removed
	assert dev.has_been_removed()
	assert parent.has_been_removed()
	assert dev.removal_pending()
	assert parent.removal_pending()
	assert voidptr(dev.driver) == voidptr(driver)
	assert dev.driver_data == voidptr(0x1234)
	assert dev.dma == voidptr(0x5678)
	assert voidptr(dev.parent) == voidptr(parent)
	assert driver.bound == 0
	assert device_count() == 0
	assert fixture_dma_releases == 0
	calls := fixture_checked_calls
	fixture_release_ok = true
	// A removed function may be replaced at its BDF. Retrying remove cannot
	// silently free a still-referenced record or issue config to that device.
	assert !remove(mut dev)
	assert !remove(mut parent)
	assert fixture_checked_calls == calls
	assert fixture_dma_releases == 0
	assert dev.driver_data == voidptr(0x1234)
	fixture_dispose_pin(mut dev)
	fixture_dispose_pin(mut parent)
}

fn test_shutdown_checks_failed_probe_owners_before_guard() {
	fixture_reset()
	fixture_probe_ok = false
	fixture_release_ok = false
	fixture_shutdown_ready = false
	mut driver := fixture_driver(true)
	driver.shutdown = fixture_shutdown
	driver.shutdown_complete = fixture_shutdown_complete
	mut dev := fixture_device()
	assert dev.state == .failed
	assert dev.cleanup_pending
	assert !shutdown_quiesce_all()
	assert fixture_shutdown_calls == 1
	assert fixture_guard_calls == 1
	assert fixture_guard_after_shutdown == 1
	assert fixture_dma_releases == 0
	fixture_release_ok = true
	assert unbind(mut dev)
	assert remove(mut dev)
}

fn test_shutdown_guard_sees_off_table_quarantined_owners() {
	fixture_reset()
	fixture_release_ok = false
	fixture_shutdown_ready = false
	mut driver := fixture_driver(true)
	driver.shutdown = fixture_shutdown
	driver.shutdown_complete = fixture_shutdown_complete
	mut dev := fixture_device()
	assert !remove(mut dev)
	assert device_count() == 0
	assert driver.bound == 0
	assert !shutdown_quiesce_all()
	assert fixture_shutdown_calls == 0
	assert fixture_guard_calls == 1
	assert fixture_dma_releases == 0
	assert dev.driver_data == voidptr(0x1234)
	fixture_dispose_pin(mut dev)
}

fn test_shutdown_without_new_guard_keeps_legacy_behavior() {
	fixture_reset()
	mut driver := fixture_driver(false)
	driver.shutdown = fixture_shutdown
	mut dev := fixture_device()
	assert shutdown_quiesce_all()
	assert fixture_shutdown_calls == 1
	assert fixture_guard_calls == 0
	assert remove(mut dev)
}
