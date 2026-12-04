// SPDX-License-Identifier: GPL-2.0-only
@[has_globals]
module linuxkpi

__global (
	higher_half u64
	fixture_msix_table [32]u32
	fixture_msix_group u64
	fixture_msix_handles [3]u64
	fixture_msix_irqs [3]u32
	fixture_msix_enable_observed_handler bool
	fixture_identity_reads_until_failure i32
)

const fixture_msix_bar = u64(0xe0000000)
const fixture_msix_bar_length = u64(0x4000)
const fixture_msix_table_length = u64(5 * 16)

fn fixture_msix_reset_state() {
	pci_msix_groups = [8]PciMsixGroup{}
	higher_half = 0
	fixture_msix_table = [32]u32{}
	fixture_msix_group = 0
	fixture_msix_handles = [3]u64{}
	fixture_msix_irqs = [3]u32{}
	fixture_msix_enable_observed_handler = false
	fixture_identity_reads_until_failure = -1
}

fn fixture_msix_mapping() voidptr {
	return unsafe { voidptr(&fixture_msix_table[0]) }
}

fn fixture_msix_reset() {
	fixture_reset()
	// Both MSI and a five-entry MSI-X capability, like the QEMU 82574.
	fixture_put(0x50, 2, 0x7005)
	fixture_put(0x70, 2, 0x11)
	fixture_put(0x72, 2, 4)
	fixture_put(0x74, 4, 3)
	fixture_put(0x78, 4, 0x2003)
	fixture_put(0x1c, 4, u32(fixture_msix_bar))
	for index in 0 .. 8 {
		fixture_msix_table[index * 4] = 0xfee04000
		fixture_msix_table[index * 4 + 1] = 0
		fixture_msix_table[index * 4 + 2] = 0x40a0 + u32(index)
		// Unrequested entries 3/4 need masking too, even when initially clear.
		fixture_msix_table[index * 4 + 3] = u32(index) & 1
	}
	// Use actual native ordered MMIO loads/stores against host memory.
	higher_half = u64(fixture_msix_mapping()) - fixture_msix_bar
}

fn fixture_msix_try_allocate() i32 {
	mut entries := [u32(0), 1, 2]!
	return pci_msix_allocate(fixture_owner(), fixture_msix_bar, fixture_msix_bar_length,
		fixture_msix_bar, fixture_msix_mapping(), fixture_msix_table_length,
		unsafe { &entries[0] }, 3, &fixture_msix_group,
		unsafe { &fixture_msix_handles[0] }, unsafe { &fixture_msix_irqs[0] })
}

fn fixture_msix_allocate() {
	status := fixture_msix_try_allocate()
	assert status == 0
	assert fixture_msix_group != 0
	assert fixture_get(0x72, 2) == 0x4004
	for index in 0 .. 3 {
		assert fixture_msix_handles[index] != 0
		assert fixture_msix_irqs[index] >= 32 && fixture_msix_irqs[index] < 240
		assert fixture_msix_table[index * 4] == (u32(0xfee00000) | (cpu_locals[0].lapic_id << 12))
		assert fixture_msix_table[index * 4 + 1] == 0
		assert fixture_msix_table[index * 4 + 2] == (0x4000 | fixture_msix_irqs[index])
	}
	for index in 0 .. 5 { assert fixture_msix_table[index * 4 + 3] & 1 != 0 }
}

fn fixture_msix_select(index u32) {
	fixture_handle = fixture_msix_handles[index]
	fixture_irq = fixture_msix_irqs[index]
}

fn fixture_msix_request(index u32) {
	fixture_msix_select(index)
	status := pci_msi_request(fixture_handle, voidptr(fixture_callback), voidptr(0x9876), 0)
	assert status == 0
	assert fixture_msix_enable_observed_handler
	assert fixture_get(0x72, 2) == 0x8004
	assert fixture_msix_table[index * 4 + 3] & 1 == 0
}

fn fixture_msix_free(index u32) {
	fixture_msix_select(index)
	status := pci_msi_free_irq(fixture_handle, voidptr(0x9876), 0)
	assert status == 0
	assert fixture_msix_table[index * 4 + 3] & 1 != 0
}
