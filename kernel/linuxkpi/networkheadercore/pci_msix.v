// SPDX-License-Identifier: GPL-2.0-only
// Bounded MSI-X ownership around genuine Linux records and claimed BAR leases.
@[translated]
module networkheadercore
#include "linuxkpi_pci_v_contract.h"

fn C.vinix_linuxkpi_pci_msix_allocate(voidptr, u64, u64, u64, voidptr, u64,
	&u32, u32, &u64, &u64, &u32) i32
fn C.vinix_linuxkpi_pci_msix_release(u64) i32

struct PciMsixLayout {
	bar_start u64
	bar_length u64
	table_physical u64
	table_length u64
	table_count u32
}

// The native backend independently validates the same capability and BAR.
// The bounded profile covers all advertised entries, including unselected
// ones, and requires table and PBA to occupy the same claimed memory BAR.
fn pci_msix_layout(slot &PciBinding) (PciMsixLayout, i32) {
	unsafe {
		capability := u32(slot.device.msix_cap)
		if capability == 0 { return PciMsixLayout{}, -95 }
		if capability > 0xf4 { return PciMsixLayout{}, -22 }
		control, control_status := pci_raw_read(slot, capability + 2, 2)
		if control_status != 0 { return PciMsixLayout{}, control_status }
		if control & 0x8000 != 0 { return PciMsixLayout{}, -16 }
		count := (control & 0x7ff) + 1
		if count > 8 { return PciMsixLayout{}, -95 }
		table, table_status := pci_raw_read(slot, capability + 4, 4)
		if table_status != 0 { return PciMsixLayout{}, table_status }
		pba, pba_status := pci_raw_read(slot, capability + 8, 4)
		if pba_status != 0 { return PciMsixLayout{}, pba_status }
		bar := table & 7
		if bar >= 6 || pba & 7 != bar { return PciMsixLayout{}, -95 }
		flags := pci_enter()
		defer { pci_leave(flags) }
		start := pci_resource_value(slot.device.resource[bar].start)
		end := pci_resource_value(slot.device.resource[bar].end)
		if start == 0 || end < start { return PciMsixLayout{}, -22 }
		length := end - start + 1
		table_offset := u64(table & ~u32(7))
		pba_offset := u64(pba & ~u32(7))
		table_length := u64(count) * 16
		// count<=8 means exactly one 64-bit pending-bit array word.
		if table_offset > length || table_length > length - table_offset
			|| pba_offset > length || u64(8) > length - pba_offset
			|| (table_offset < pba_offset + 8 && pba_offset < table_offset + table_length) {
			return PciMsixLayout{}, -22
		}
		physical := start + table_offset
		if !pci_mmio_contains(slot, bar, physical, table_length) {
			return PciMsixLayout{}, -16
		}
		return PciMsixLayout{bar_start: start, bar_length: length,
			table_physical: physical, table_length: table_length, table_count: count}, 0
	}
}

fn pci_msix_map_table(layout PciMsixLayout) voidptr {
	unsafe {
		offset := &C.vnp_resource_size(C.vinix_stack_alloc(8))
		size := &C.vnp_ulong(C.vinix_stack_alloc(8))
		pci_store_u64(offset, layout.table_physical)
		pci_store_u64(size, layout.table_length)
		return pci_ioremap(*offset, *size)
	}
}

@[export: 'pci_enable_msix_range']
pub fn pci_enable_msix_range(device &C.pci_dev, entries &C.msix_entry,
	minimum i32, maximum i32) i32 {
	unsafe {
		if entries == nil || minimum < 1 || maximum < minimum { return -22 }
		limit := if maximum > 3 { i32(3) } else { maximum }
		if minimum > limit { return -28 }
		slot := pci_acquire(voidptr(device)) or { return -19 }
		defer { pci_put(slot) }
		if !pci_irq_sleep_lock(slot) { return -35 }
		defer { pci_irq_sleep_unlock(slot) }
		flags := pci_enter()
		if slot.phase != .preparing || slot.irq_busy || slot.error != 0
			|| slot.irq_quarantined || slot.msix_group != 0 || pci_irq_owned_locked(slot)
			|| device.msi_enabled != 0 || device.msix_enabled != 0 {
			pci_leave(flags)
			return -16
		}
		pci_leave(flags)
		layout, layout_status := pci_msix_layout(slot)
		if layout_status != 0 { return layout_status }
		count := if u32(limit) > layout.table_count { i32(layout.table_count) } else { limit }
		if count < minimum { return -28 }
		indices := &u32(C.vinix_stack_alloc(12))
		for i in 0 .. int(count) {
			indices[i] = u32(entries[i].entry)
			if indices[i] >= layout.table_count { return -22 }
			for j in 0 .. i { if indices[j] == indices[i] { return -22 } }
		}
		prepare := pci_enter()
		if slot.phase != .preparing || slot.error != 0 || slot.irq_quarantined {
			pci_leave(prepare)
			return -16
		}
		slot.irq_busy = true
		pci_leave(prepare)
		table := pci_msix_map_table(layout)
		if table == nil {
			failed := pci_enter()
			slot.irq_busy = false
			pci_leave(failed)
			return -12
		}
		group_out := &u64(C.vinix_stack_alloc(8))
		handles := &u64(C.vinix_stack_alloc(24))
		irqs := &u32(C.vinix_stack_alloc(12))
		*group_out = 0
		C.memset(handles, 0, 24)
		C.memset(irqs, 0, 12)
		mut status := C.vinix_linuxkpi_pci_msix_allocate(slot.native_owner,
			layout.bar_start, layout.bar_length, layout.table_physical, table,
			layout.table_length, indices, u32(count), group_out, handles, irqs)
		group := *group_out
		if group == 0 {
			// The backend promises no ownership when its group output is zero.
			// A contradictory success/handle cannot safely surrender this lease.
			if status == 0 { C.vinix_linuxkpi_pci_native_fatal() }
			for i in 0 .. 3 {
				if handles[i] != 0 { C.vinix_linuxkpi_pci_native_fatal() }
			}
			pci_iounmap(&C.vnp_mmio_volatile_void(table))
			failed := pci_enter()
			slot.irq_busy = false
			pci_leave(failed)
			return status
		}
		publish := pci_enter()
		slot.msix_group = group
		slot.msix_table = table
		for i in 0 .. int(count) {
			slot.interrupts[i].handle = handles[i]
			slot.interrupts[i].irq = irqs[i]
			if status == 0 && (handles[i] == 0 || irqs[i] < 32 || irqs[i] >= 0xf0) { status = -5 }
			for j in 0 .. i {
				if status == 0 && (handles[j] == handles[i] || irqs[j] == irqs[i]) { status = -5 }
			}
		}
		if status == 0 && (slot.phase != .preparing || slot.error != 0 || slot.irq_quarantined) { status = -16 }
		if status == 0 { device.msix_enabled = 1 }
		if status != 0 && slot.error == 0 { slot.error = status }
		slot.irq_busy = false
		pci_leave(publish)
		if status != 0 {
			// Retained native ownership also retains the exact table lease.
			pci_network_fence(voidptr(slot))
			pci_poison_dma(slot)
			return status
		}
		for i in 0 .. int(count) { entries[i].vector = irqs[i] }
		return count
	}
}

// e1000e's request_msix can fail after registering earlier vectors and then
// call the void pci_disable_msix without free_irq. Revoke every such callback
// before allowing its original unwind to free names, rings or netdev storage.
// The quarantined group, table mapping and DMA owner remain retained.
// The caller holds the owner's IRQ mutex, but no spinlock across these waits.
fn pci_msix_quarantine_callbacks(slot &PciBinding) {
	unsafe {
		pci_record_error(slot, -16)
		pci_network_fence(voidptr(slot))
		pci_poison_dma(slot)
		for i in 0 .. 3 {
			flags := pci_enter()
			handle := slot.interrupts[i].handle
			registered := slot.interrupts[i].registered
			pci_leave(flags)
			if !registered { continue }
			status := C.vinix_linuxkpi_pci_msi_quarantine_detach(handle, voidptr(slot), 5000000000)
			if status != 0 {
				pci_probe_failure((u32(slot.bus.number) << 8) | slot.device.devfn,
					slot.token, c'msix-callback-drain', status)
				C.vinix_linuxkpi_pci_native_fatal()
			}
			finish := pci_enter()
			slot.interrupts[i].registered = false
			slot.interrupts[i].handler = nil
			slot.interrupts[i].argument = nil
			slot.interrupts[i].name = nil
			pci_leave(finish)
		}
	}
}

fn pci_release_msix(slot &PciBinding) i32 {
	unsafe {
		if !pci_irq_sleep_lock(slot) { return -35 }
		defer { pci_irq_sleep_unlock(slot) }
		flags := pci_enter()
		group := slot.msix_group
		if group == 0 { pci_leave(flags); return 0 }
		if slot.irq_busy { pci_leave(flags); return -16 }
		registered := pci_irq_registered_locked(slot)
		slot.irq_busy = true
		pci_leave(flags)
		if registered {
			pci_msix_quarantine_callbacks(slot)
			finish := pci_enter()
			slot.irq_busy = false
			pci_leave(finish)
			return -16
		}
		status := C.vinix_linuxkpi_pci_msix_release(group)
		if status == 0 {
			finish := pci_enter()
			table := slot.msix_table
			slot.msix_group = 0
			slot.msix_table = nil
			slot.device.msix_enabled = 0
			for i in 0 .. 3 {
				slot.interrupts[i].handle = 0
				slot.interrupts[i].irq = 0
			}
			pci_leave(finish)
			// The native group has stopped and restored every table entry and
			// released its vectors. Only now may this exact BAR lease retire.
			pci_iounmap(&C.vnp_mmio_volatile_void(table))
		}
		completed := pci_enter()
		slot.irq_busy = false
		pci_leave(completed)
		return status
	}
}

@[export: 'pci_disable_msix']
pub fn pci_disable_msix(device &C.pci_dev) {
	unsafe {
		if device == nil { return }
		slot := pci_acquire(voidptr(device)) or { C.WARN_ON_ONCE(true); return }
		defer { pci_put(slot) }
		status := pci_release_msix(slot)
		if status != 0 {
			pci_probe_failure((u32(slot.bus.number) << 8) | slot.device.devfn,
				slot.token, c'msix-release', status)
			pci_record_error(slot, status)
			pci_network_fence(voidptr(slot))
			pci_poison_dma(slot)
			C.WARN_ON_ONCE(true)
		}
	}
}
