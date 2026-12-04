// SPDX-License-Identifier: GPL-2.0-only
module linuxkpi

import devcore
import sched
import x86.apic
import x86.idt

fn test_request_dispatch_and_generation_checked_release_use_actual_native_code() {
	fixture_reset()
	original := fixture_config
	fixture_allocate()
	handle := fixture_handle
	vector := fixture_irq
	fixture_request(voidptr(fixture_callback))
	fixture_deliver()
	assert fixture_callbacks == 1
	assert apic.fixture_eois() == 1
	assert pci_irq_slots[vector].active == 0
	assert pci_msi_free_irq(handle, voidptr(0x9876), 0) == 0
	fixture_deliver()
	assert fixture_callbacks == 1
	assert apic.fixture_eois() == 2
	assert pci_msi_release(handle) == 0
	assert fixture_config == original
	assert !pci_irq_slots[vector].occupied
	assert idt.fixture_handler() != unsafe { nil }
	fixture_deliver()
	assert fixture_callbacks == 1
	fixture_allocate()
	assert fixture_irq == vector
	assert fixture_handle != handle
	assert pci_msi_release(handle) == pci_irq_invalid
	assert pci_irq_slots[vector].occupied
	assert pci_msi_release(fixture_handle) == 0
}

fn test_real_callback_can_disable_without_waiting_and_cannot_free_itself() {
	fixture_reset()
	fixture_allocate()
	fixture_request(voidptr(fixture_callback_disable))
	fixture_deliver()
	assert fixture_callbacks == 1
	assert pci_irq_slots[fixture_irq].disable_depth == 1
	assert !pci_irq_slots[fixture_irq].accepting
	fixture_deliver()
	assert fixture_callbacks == 1
	assert pci_msi_enable(fixture_handle) == 0
	fixture_deliver()
	assert fixture_callbacks == 2
	assert pci_irq_slots[fixture_irq].disable_depth == 1
	assert pci_msi_free_irq(fixture_handle, voidptr(0x9876), 0) == 0
	assert pci_msi_release(fixture_handle) == 0
}

fn test_synchronize_allows_callback_disable_but_free_excludes_reactivation() {
	fixture_reset()
	fixture_allocate()
	fixture_request(voidptr(fixture_callback))
	pci_irq_slots[fixture_irq].active = 1
	sched.fixture_hook(fixture_finish_during_synchronize)
	assert pci_msi_synchronize(fixture_handle, 1000000) == 0
	assert fixture_scheduled
	assert fixture_control_status == 0
	assert pci_irq_slots[fixture_irq].registered
	assert pci_irq_slots[fixture_irq].disable_depth == 1
	assert !pci_irq_slots[fixture_irq].busy
	fixture_scheduled = false
	pci_irq_slots[fixture_irq].active = 1
	sched.fixture_hook(fixture_finish_during_free)
	assert pci_msi_free_irq(fixture_handle, voidptr(0x9876), 1000000) == 0
	assert fixture_scheduled
	assert !pci_irq_slots[fixture_irq].registered
	assert pci_msi_release(fixture_handle) == 0
}

fn test_disable_failure_and_drain_timeout_retain_the_callback_and_lease() {
	fixture_reset()
	fixture_allocate()
	fixture_request(voidptr(fixture_callback))
	fixture_write_failure = true
	assert pci_msi_free_irq(fixture_handle, voidptr(0x9876), 0) != 0
	assert pci_irq_slots[fixture_irq].registered
	assert pci_irq_slots[fixture_irq].dev_id == voidptr(0x9876)
	assert pci_irq_slots[fixture_irq].occupied
	assert !pci_irq_slots[fixture_irq].accepting
	assert pci_msi_release(fixture_handle) == pci_irq_busy
	fixture_write_failure = false
	pci_irq_slots[fixture_irq].active = 1
	assert pci_msi_free_irq(fixture_handle, voidptr(0x9876), 0) == pci_irq_timeout
	assert pci_irq_slots[fixture_irq].registered
	assert pci_irq_slots[fixture_irq].dev_id == voidptr(0x9876)
	assert pci_irq_slots[fixture_irq].occupied
	assert !pci_irq_slots[fixture_irq].busy
	pci_irq_slots[fixture_irq].active = 0
	assert pci_msi_free_irq(fixture_handle, voidptr(0x9876), 0) == 0
	assert pci_msi_release(fixture_handle) == 0
}

fn test_failed_allocation_with_uncertain_rollback_returns_a_retained_handle() {
	fixture_reset()
	fixture_write_failure = true
	fixture_write_after_failure = true
	assert pci_msi_allocate(fixture_owner(), &fixture_handle, &fixture_irq) != 0
	assert fixture_handle != 0
	assert pci_irq_slots[fixture_irq].occupied
	assert pci_msi_release(fixture_handle) != 0
	assert pci_irq_slots[fixture_irq].occupied
	fixture_write_failure = false
	assert pci_msi_release(fixture_handle) == 0
	assert !pci_irq_slots[fixture_irq].occupied
}

fn test_failed_request_never_retains_its_callback_but_keeps_config_ownership() {
	fixture_reset()
	fixture_allocate()
	fixture_write_failure = true
	assert pci_msi_request(fixture_handle, voidptr(fixture_callback), voidptr(0x9876), 0) != 0
	assert !pci_irq_slots[fixture_irq].registered
	assert pci_irq_slots[fixture_irq].callback == unsafe { nil }
	assert pci_irq_slots[fixture_irq].dev_id == unsafe { nil }
	fixture_deliver()
	assert fixture_callbacks == 0
	assert pci_msi_release(fixture_handle) != 0
	assert pci_irq_slots[fixture_irq].occupied
	fixture_write_failure = false
	assert pci_msi_release(fixture_handle) == 0
}

fn test_removed_owner_never_writes_configuration_of_a_replacement() {
	fixture_reset()
	fixture_allocate()
	fixture_request(voidptr(fixture_callback))
	devcore.fixture_mark_removed()
	before := fixture_config
	assert pci_msi_free_irq(fixture_handle, voidptr(0x9876), 0) == pci_irq_no_device
	assert fixture_config == before
	assert pci_irq_slots[fixture_irq].registered
	assert pci_irq_slots[fixture_irq].occupied
	assert pci_msi_enable(fixture_handle) == pci_irq_busy
}

fn test_duplicate_unsupported_and_wrong_context_requests_are_explicit() {
	fixture_reset()
	fixture_allocate()
	mut duplicate_handle := u64(0)
	mut duplicate_irq := u32(0)
	assert pci_msi_allocate(fixture_owner(), &duplicate_handle, &duplicate_irq) == pci_irq_busy
	assert duplicate_handle == fixture_handle
	assert duplicate_irq == fixture_irq
	assert pci_msi_request(fixture_handle, voidptr(fixture_callback), unsafe { nil }, 1) == pci_irq_unsupported
	fixture_ordinary_task = false
	assert pci_msi_request(fixture_handle, voidptr(fixture_callback), unsafe { nil }, 0) == pci_irq_deadlock
	assert pci_msi_synchronize(fixture_handle, 0) == pci_irq_deadlock
	fixture_ordinary_task = true
	assert pci_msi_release(fixture_handle) == 0
}

fn test_atomic_publication_is_nonwaiting_but_ordinary_entry_keeps_context_check() {
	fixture_reset()
	fixture_allocate()
	fixture_ordinary_task = false
	assert pci_msi_request(fixture_handle, voidptr(fixture_callback), voidptr(0x9876), 0) == pci_irq_deadlock
	assert pci_msi_request_atomic(fixture_handle, voidptr(fixture_callback), voidptr(0x9876), 0) == 0
	assert fixture_enable_observed_handler
	fixture_ordinary_task = true
	assert pci_msi_free_irq(fixture_handle, voidptr(0x9876), 0) == 0
	assert pci_msi_release(fixture_handle) == 0
}

fn test_request_write_takes_effect_then_errors_without_exposing_callback() {
	fixture_reset()
	fixture_allocate()
	fixture_write_failure = true
	fixture_write_after_failure = true
	fixture_fail_offset = 0x52
	assert pci_msi_request(fixture_handle, voidptr(fixture_callback), voidptr(0x9876), 0) != 0
	// The enable write took effect, then both it and the rollback write
	// reported failure. Never infer final hardware state from either error.
	assert fixture_enable_observed_handler
	assert pci_irq_slots[fixture_irq].transaction.phase() == .unknown
	assert !pci_irq_slots[fixture_irq].registered
	assert pci_irq_slots[fixture_irq].callback == unsafe { nil }
	fixture_deliver()
	assert fixture_callbacks == 0
	assert pci_msi_release(fixture_handle) != 0
	assert pci_irq_slots[fixture_irq].occupied
	fixture_write_failure = false
	assert pci_msi_release(fixture_handle) == 0
}

fn test_quarantine_detach_clears_only_drained_callback_and_keeps_failed_hardware_lease() {
	fixture_reset()
	fixture_allocate()
	fixture_request(voidptr(fixture_callback))
	fixture_write_failure = true
	assert pci_msi_free_irq(fixture_handle, voidptr(0x9876), 0) != 0
	pci_irq_slots[fixture_irq].active = 1
	assert pci_msi_quarantine_detach(fixture_handle, voidptr(0x9876), 0) == pci_irq_timeout
	assert pci_irq_slots[fixture_irq].registered
	assert pci_irq_slots[fixture_irq].dev_id == voidptr(0x9876)
	pci_irq_slots[fixture_irq].active = 0
	assert pci_msi_quarantine_detach(fixture_handle, voidptr(0x9876), 0) == 0
	assert !pci_irq_slots[fixture_irq].registered
	assert pci_irq_slots[fixture_irq].callback == unsafe { nil }
	assert pci_irq_slots[fixture_irq].occupied
	fixture_deliver()
	assert fixture_callbacks == 0
	assert pci_msi_release(fixture_handle) != 0
	fixture_write_failure = false
	assert pci_msi_release(fixture_handle) == 0
}

fn test_removed_owner_can_revoke_callback_but_never_restore_replacement_config() {
	fixture_reset()
	fixture_allocate()
	fixture_request(voidptr(fixture_callback))
	devcore.fixture_mark_removed()
	before := fixture_config
	assert pci_msi_quarantine_detach(fixture_handle, voidptr(0x9876), 0) == 0
	assert pci_irq_slots[fixture_irq].callback == unsafe { nil }
	assert pci_msi_release(fixture_handle) == pci_irq_no_device
	assert pci_irq_slots[fixture_irq].occupied
	assert fixture_config == before
}

fn test_firmware_enabled_msi_is_rejected_without_writing_its_state() {
	fixture_reset()
	fixture_put(0x52, 2, 0x181)
	before := fixture_config
	assert pci_msi_allocate(fixture_owner(), &fixture_handle, &fixture_irq) == pci_irq_busy
	assert fixture_handle == 0
	assert fixture_irq == 0
	assert fixture_config == before
}
