// SPDX-License-Identifier: GPL-2.0-only
// Exercise the actual assembly dispatch table before any Ethernet MSI source
// is enabled. Use the permanent PCI dispatcher so its bank remains compatible.
module linuxkpi

import x86.idt

fn pci_irq_dispatch_native_selftest() bool {
	dispatcher := voidptr(pci_irq_interrupt)
	mut lease := idt.allocate_managed_vector(dispatcher) or { return false }
	mut live := true
	defer {
		if live { idt.release_managed_vector(lease, dispatcher) }
	}
	first := lease
	// Release checks the actual interrupt_table entry, so writing a temporary
	// instead of publishing the handler cannot pass this regression.
	if !idt.release_managed_vector(lease, dispatcher) { return false }
	live = false

	lease = idt.allocate_managed_vector(dispatcher) or { return false }
	live = true
	if lease.vector != first.vector || lease.generation <= first.generation {
		return false
	}
	// A stale generation must not retire the newly acquired vector.
	if idt.release_managed_vector(first, dispatcher) { return false }
	if !idt.release_managed_vector(lease, dispatcher) { return false }
	live = false
	return true
}
