// SPDX-License-Identifier: GPL-2.0-only
module linuxkpi

import devcore
import sched
import x86.idt

fn test_msix_group_arms_only_published_vectors_dispatches_and_restores_all_entries() {
	fixture_msix_reset()
	original_config := fixture_config
	original_table := fixture_msix_table
	fixture_msix_allocate()
	group := fixture_msix_group
	first_handle := fixture_msix_handles[0]
	for index in 0 .. 3 {
		// Original sw_init synchronizes each vector before requesting handlers.
		assert pci_msi_synchronize(fixture_msix_handles[index], 0) == 0
	}
	for index in u32(0) .. 3 {
		fixture_msix_request(index)
		for pending in index + 1 .. 5 {
			assert fixture_msix_table[pending * 4 + 3] & 1 != 0
		}
		fixture_deliver()
	}
	assert fixture_callbacks == 3
	assert pci_msi_release(first_handle) == pci_irq_invalid
	assert pci_msix_release(group) == pci_irq_busy
	for index in u32(0) .. 3 { fixture_msix_free(index) }
	assert pci_msix_release(group) == 0
	assert fixture_config == original_config
	assert fixture_msix_table == original_table
	assert pci_msi_synchronize(first_handle, 0) == pci_irq_invalid
	fixture_msix_allocate()
	assert fixture_msix_group != group
	assert fixture_msix_handles[0] != first_handle
	assert pci_msix_release(group) == pci_irq_invalid
	assert pci_msix_release(fixture_msix_group) == 0
}

fn test_msix_nested_mask_drain_timeout_and_sibling_admission_use_native_paths() {
	fixture_msix_reset()
	fixture_msix_allocate()
	fixture_msix_request(0)
	fixture_msix_request(1)
	fixture_msix_select(0)
	assert pci_msi_disable(fixture_handle) == 0
	assert pci_msi_disable(fixture_handle) == 0
	assert fixture_msix_table[3] & 1 != 0
	assert fixture_msix_table[7] & 1 == 0
	fixture_deliver()
	assert fixture_callbacks == 0
	assert pci_msi_enable(fixture_handle) == 0
	assert fixture_msix_table[3] & 1 != 0
	assert pci_msi_enable(fixture_handle) == 0
	fixture_deliver()
	assert fixture_callbacks == 1
	pci_irq_slots[fixture_irq].active = 1
	assert pci_msi_free_irq(fixture_handle, voidptr(0x9876), 0) == pci_irq_timeout
	assert pci_irq_slots[fixture_irq].registered
	assert pci_msix_release(fixture_msix_group) == pci_irq_busy
	sched.fixture_hook(fixture_finish_during_free)
	assert pci_msi_free_irq(fixture_handle, voidptr(0x9876), 1000000) == 0
	assert fixture_scheduled
	fixture_msix_select(1)
	fixture_deliver()
	assert fixture_callbacks == 2
	fixture_msix_free(1)
	assert pci_msix_release(fixture_msix_group) == 0
}

fn test_msix_partial_registration_and_command_restore_failure_retain_group() {
	fixture_msix_reset()
	original_config := fixture_config
	original_table := fixture_msix_table
	fixture_msix_allocate()
	fixture_msix_request(0)
	fixture_msix_select(1)
	fixture_write_failure = true
	fixture_fail_offset = 4
	assert pci_msi_request(fixture_handle, voidptr(fixture_callback), voidptr(0x9876), 0) != 0
	assert !pci_irq_slots[fixture_irq].registered
	assert fixture_msix_table[7] & 1 != 0
	assert pci_msix_release(fixture_msix_group) == pci_irq_busy
	fixture_msix_free(0)
	assert pci_msix_release(fixture_msix_group) != 0
	assert pci_msix_groups[0].occupied
	assert pci_irq_slots[fixture_msix_irqs[0]].occupied
	fixture_write_failure = false
	assert pci_msix_release(fixture_msix_group) == 0
	assert fixture_config == original_config
	assert fixture_msix_table == original_table
}

fn test_msix_uncertain_prepare_retains_mapping_and_all_vector_handles_until_retry() {
	fixture_msix_reset()
	original_config := fixture_config
	original_table := fixture_msix_table
	fixture_write_failure = true
	fixture_write_after_failure = true
	fixture_fail_offset = 0x72
	assert fixture_msix_try_allocate() != 0
	assert fixture_msix_group != 0
	for index in 0 .. 3 {
		assert fixture_msix_handles[index] != 0
		assert pci_irq_slots[fixture_msix_irqs[index]].occupied
	}
	assert pci_msix_release(fixture_msix_group) != 0
	mut handle := u64(0)
	mut irq := u32(0)
	assert pci_msi_allocate(fixture_owner(), &handle, &irq) == pci_irq_busy
	assert handle == 0 && irq == 0
	fixture_write_failure = false
	assert pci_msix_release(fixture_msix_group) == 0
	assert fixture_config == original_config
	assert fixture_msix_table == original_table
}

fn test_msix_partial_vector_allocation_rolls_back_before_touching_hardware() {
	fixture_msix_reset()
	original_config := fixture_config
	original_table := fixture_msix_table
	idt.fixture_limit_allocations(2)
	assert fixture_msix_try_allocate() == pci_irq_no_space
	assert fixture_msix_group == 0
	assert fixture_msix_handles == [3]u64{}
	assert fixture_msix_irqs == [3]u32{}
	assert fixture_config == original_config
	assert fixture_msix_table == original_table
	for index in 32 .. 240 { assert !pci_irq_slots[index].occupied }
	idt.fixture_limit_allocations(-1)
	fixture_msix_allocate()
	assert pci_msix_release(fixture_msix_group) == 0
}

fn test_msix_table_unmask_takes_effect_then_readback_errors_without_losing_older_handler() {
	fixture_msix_reset()
	original_config := fixture_config
	original_table := fixture_msix_table
	fixture_msix_allocate()
	fixture_msix_request(0)
	fixture_msix_select(1)
	// Two identity checks for INTx control, then the table write's identity
	// check. Fail the following check, after the actual MMIO unmask store.
	fixture_identity_reads_until_failure = 3
	assert pci_msi_request(fixture_handle, voidptr(fixture_callback), voidptr(0x9876), 0) == pci_irq_no_device
	assert fixture_msix_table[7] & 1 == 0
	assert !pci_irq_slots[fixture_irq].registered
	assert pci_irq_slots[fixture_msix_irqs[0]].registered
	assert pci_msix_groups[0].transaction.phase() == .unknown
	assert pci_msix_groups[0].table_address == fixture_msix_mapping()
	assert pci_msix_release(fixture_msix_group) == pci_irq_busy
	fixture_identity_reads_until_failure = -1
	fixture_msix_select(0)
	fixture_deliver()
	assert fixture_callbacks == 1
	fixture_msix_free(0)
	assert pci_msix_release(fixture_msix_group) == 0
	assert fixture_config == original_config
	assert fixture_msix_table == original_table
}

fn test_msix_partial_idt_release_retains_only_live_members_and_rejects_stale_group() {
	fixture_msix_reset()
	fixture_msix_allocate()
	group := fixture_msix_group
	first_vector := fixture_msix_irqs[0]
	idt.fixture_limit_releases(1)
	assert pci_msix_release(group) == pci_irq_io
	assert pci_msix_groups[0].occupied
	assert pci_msix_groups[0].live_vectors == 6
	assert !pci_irq_slots[first_vector].occupied
	// A released member may be reused independently; retry must not free it.
	other := idt.allocate_managed_vector(voidptr(pci_irq_interrupt)) or { panic('missing released vector') }
	assert u32(other.vector) == first_vector
	idt.fixture_limit_releases(-1)
	assert pci_msix_release(group) == 0
	assert idt.release_managed_vector(other, voidptr(pci_irq_interrupt))
	assert pci_msix_release(group) == pci_irq_invalid
}

fn test_msix_removed_owner_can_detach_but_cannot_touch_replacement_table_or_config() {
	fixture_msix_reset()
	fixture_msix_allocate()
	fixture_msix_request(0)
	devcore.fixture_mark_removed()
	before_config := fixture_config
	before_table := fixture_msix_table
	assert pci_msi_free_irq(fixture_handle, voidptr(0x9876), 0) == pci_irq_no_device
	assert pci_irq_slots[fixture_irq].registered
	assert pci_msi_quarantine_detach(fixture_handle, voidptr(0x9876), 0) == 0
	assert pci_msix_release(fixture_msix_group) == pci_irq_no_device
	assert pci_msix_groups[0].occupied
	assert fixture_config == before_config
	assert fixture_msix_table == before_table
}

fn test_msix_mapping_identity_extents_and_owned_capability_are_validated_before_writes() {
	fixture_msix_reset()
	original_table := fixture_msix_table
	mut entries := [u32(0), 1, 2]!
	// Wrong native mapping, even with a plausible physical BAR address.
	assert pci_msix_allocate(fixture_owner(), fixture_msix_bar, fixture_msix_bar_length,
		fixture_msix_bar, voidptr(0x1234), fixture_msix_table_length,
		unsafe { &entries[0] }, 3, &fixture_msix_group,
		unsafe { &fixture_msix_handles[0] }, unsafe { &fixture_msix_irqs[0] }) == pci_irq_invalid
	assert fixture_msix_group == 0
	fixture_put(0x78, 4, 0x4003) // PBA falls outside the claimed BAR.
	assert fixture_msix_try_allocate() == pci_irq_invalid
	fixture_put(0x78, 4, 3) // PBA overlaps the table.
	assert fixture_msix_try_allocate() == pci_irq_invalid
	fixture_put(0x78, 4, 0x2003)
	fixture_put(0x18, 4, 0xe0000004) // BIR3 now names the high half of BAR2.
	assert fixture_msix_try_allocate() == pci_irq_invalid
	fixture_put(0x18, 4, 0)
	fixture_put(0x72, 2, 0x8004)
	assert fixture_msix_try_allocate() == pci_irq_busy
	assert fixture_msix_group == 0
	assert fixture_msix_table == original_table
	for index in 32 .. 240 { assert !pci_irq_slots[index].occupied }
}
