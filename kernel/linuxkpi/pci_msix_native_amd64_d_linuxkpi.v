// SPDX-License-Identifier: GPL-2.0-only
// Bounded MSI-X groups reuse the managed-vector dispatcher and callback drain.
// The facade retains the claimed, UC/NX table mapping until group release.
@[has_globals]
module linuxkpi

import devcore
import katomic
import linuxkpi.pcimsixcore
import pci
import x86.idt
import x86.idt.vectorpool
import x86.kio

enum PciIrqMode {
	msi
	msix
}

struct PciMsixGroup {
mut:
	occupied bool
	index u8
	generation u64
	owner &devcore.Device = unsafe { nil }
	bdf u32
	identity u32
	capability u16
	table_address voidptr
	table_length u64
	count u32
	entries [3]u16
	leases [3]vectorpool.Lease
	live_vectors u8
	transaction pcimsixcore.Transaction
	original_intx_disabled bool
	intx_touched bool
}

__global pci_msix_groups [8]PciMsixGroup

fn pci_msix_token(group &PciMsixGroup) u64 {
	return (group.generation << 8) | (u64(group.index) + 1)
}

// All group and table operations below are serialized by pci_irq_lock.
fn pci_msix_lookup(handle u64) ?&PciMsixGroup {
	index := u8(handle)
	generation := handle >> 8
	if index == 0 || index > 8 || generation == 0 { return none }
	group := unsafe { &pci_msix_groups[index - 1] }
	if !group.occupied || group.generation != generation { return none }
	return group
}

fn pci_msix_check_device(group &PciMsixGroup) i32 {
	if group.owner == unsafe { nil } || group.owner.has_been_removed() {
		return pci_irq_no_device
	}
	identity, status := pci_irq_raw_read(group.bdf, 0, 4)
	if status != 0 { return status }
	if identity != group.identity || u16(identity) == 0xffff { return pci_irq_no_device }
	return 0
}

fn pci_msix_config_read(context voidptr, offset u16, width u8) (u32, i32) {
	group := unsafe { &PciMsixGroup(context) }
	status := pci_msix_check_device(group)
	if status != 0 { return u32(0), status }
	return pci_irq_raw_read(group.bdf, offset, width)
}

fn pci_msix_config_write(context voidptr, offset u16, width u8, value u32) i32 {
	group := unsafe { &PciMsixGroup(context) }
	status := pci_msix_check_device(group)
	if status != 0 { return status }
	// The transaction core verifies the identity and exact readback after this
	// write. A failed transport may already have changed the device.
	return pci_irq_transport_status(C.vinix_pci_config_write(0, group.bdf >> 8,
		(group.bdf >> 3) & 31, group.bdf & 7, u64(offset), u32(width), value))
}

fn pci_msix_table_read(context voidptr, offset u32) (u32, i32) {
	group := unsafe { &PciMsixGroup(context) }
	if group.table_address == unsafe { nil } || offset & 3 != 0
		|| group.table_length < 4 || u64(offset) > group.table_length - 4 {
		return u32(0), pci_irq_invalid
	}
	status := pci_msix_check_device(group)
	if status != 0 { return u32(0), status }
	address := unsafe { &u32(u64(group.table_address) + u64(offset)) }
	return kio.mmin(address), i32(0)
}

fn pci_msix_table_write(context voidptr, offset u32, value u32) i32 {
	group := unsafe { &PciMsixGroup(context) }
	if group.table_address == unsafe { nil } || offset & 3 != 0
		|| group.table_length < 4 || u64(offset) > group.table_length - 4 {
		return pci_irq_invalid
	}
	status := pci_msix_check_device(group)
	if status != 0 { return status }
	address := unsafe { &u32(u64(group.table_address) + u64(offset)) }
	kio.mmout(address, value)
	return 0
}

fn pci_msix_set_intx_disabled(mut group PciMsixGroup, disabled bool) i32 {
	status := pci_msix_check_device(group)
	if status != 0 { return status }
	group.intx_touched = true
	clear := if disabled { u16(0) } else { pci_irq_intx_disable }
	set := if disabled { pci_irq_intx_disable } else { u16(0) }
	result := C.vinix_pci_config_update_command(0, group.bdf >> 8,
		(group.bdf >> 3) & 31, group.bdf & 7, clear, set)
	if result != 0 { return pci_irq_transport_status(result) }
	command, read_status := pci_msix_config_read(voidptr(group), 4, 2)
	if read_status != 0 { return read_status }
	return if ((u16(command) & pci_irq_intx_disable) != 0) == disabled {
		i32(0)
	} else { pci_irq_io }
}

// Read a type-0 memory BAR without sizing or disabling a running device. A BIR
// naming the upper dword of a 64-bit BAR is never a separate memory resource.
fn pci_msix_bar_base(bdf u32, bir u8) (u64, i32) {
	if bir >= 6 { return u64(0), pci_irq_invalid }
	mut index := u8(0)
	for index < 6 {
		low, status := pci_irq_raw_read(bdf, u16(0x10) + u16(index) * 4, 4)
		if status != 0 { return u64(0), status }
		wide := low & 1 == 0 && low & 6 == 4
		if index == bir {
			if low & 1 != 0 || (low & 6 != 0 && !wide) {
				return u64(0), pci_irq_invalid
			}
			mut high := u32(0)
			if wide {
				if index == 5 { return u64(0), pci_irq_invalid }
				value, high_status := pci_irq_raw_read(bdf,
					u16(0x14) + u16(index) * 4, 4)
				if high_status != 0 { return u64(0), high_status }
				high = value
			}
			return (u64(high) << 32) | u64(low & ~u32(15)), i32(0)
		}
		index += if wide { u8(2) } else { u8(1) }
	}
	return u64(0), pci_irq_invalid
}

fn pci_msix_write_outputs(group &PciMsixGroup, handle &u64,
	handles &u64, irqs &u32) {
	unsafe { *handle = pci_msix_token(group) }
	for index := u32(0); index < group.count; index++ {
		if group.live_vectors & (u8(1) << index) == 0 { continue }
		unsafe {
			handles[index] = group.leases[index].token()
			irqs[index] = u32(group.leases[index].vector)
		}
	}
}

fn pci_msix_release_locked(mut group PciMsixGroup) i32 {
	// A group cannot restore table state while any member owns a callback.
	for index := u32(0); index < group.count; index++ {
		if group.live_vectors & (u8(1) << index) == 0 { continue }
		lease := group.leases[index]
		slot := unsafe { &pci_irq_slots[lease.vector] }
		if !slot.occupied || slot.lease != lease || slot.mode != .msix
			|| voidptr(slot.msix_group) != voidptr(group) { return pci_irq_io }
		if slot.busy || slot.registered || slot.active != 0 || slot.accepting {
			return pci_irq_busy
		}
	}
	if group.transaction.has_snapshot() {
		status := group.transaction.restore()
		if status != 0 { return status }
	}
	if group.intx_touched {
		original := group.original_intx_disabled
		status := pci_msix_set_intx_disabled(mut group, original)
		if status != 0 { return status }
	}
	for index := u32(0); index < group.count; index++ {
		if group.live_vectors & (u8(1) << index) == 0 { continue }
		lease := group.leases[index]
		if !idt.release_managed_vector(lease, voidptr(pci_irq_interrupt)) {
			return pci_irq_io
		}
		unsafe { pci_irq_slots[lease.vector] = PciIrqSlot{} }
		group.live_vectors &= ~(u8(1) << index)
	}
	// Preserve the generation even though every borrowed mapping reference is
	// now gone. A stale group token cannot name the next occupant of this slot.
	generation := group.generation
	unsafe { *group = PciMsixGroup{ generation: generation } }
	return 0
}

fn pci_msix_allocation_failed(mut group PciMsixGroup, failure i32,
	group_handle &u64, handles &u64, irqs &u32) i32 {
	cleanup := pci_msix_release_locked(mut group)
	if cleanup != 0 {
		pci_msix_write_outputs(group, group_handle, handles, irqs)
		return cleanup
	}
	return failure
}

// Mapping admission and the all-CPU cache flush have already completed in
// ioremap. The caller owns that claimed BAR extent until this group is released.
// Zero group_handle means no state from this attempt remains owned. A nonzero
// output on error is a quarantined group requiring a later checked release.
@[export: 'vinix_linuxkpi_pci_msix_allocate']
fn pci_msix_allocate(native_owner voidptr, bar_start u64, bar_length u64,
	table_physical u64, table_mapping voidptr, table_length u64,
	entries &u32, count u32, group_handle &u64, handles &u64, irqs &u32) i32 {
	if group_handle == unsafe { nil } || handles == unsafe { nil }
		|| irqs == unsafe { nil } || entries == unsafe { nil } { return pci_irq_invalid }
	unsafe { *group_handle = 0 }
	if count == 0 || count > 3 { return pci_irq_invalid }
	for index := u32(0); index < count; index++ {
		unsafe { handles[index] = 0; irqs[index] = 0 }
	}
	if !smp_boot_context() { return pci_irq_deadlock }
	if native_owner == unsafe { nil } || table_mapping == unsafe { nil }
		|| bar_start < 0x100000 || bar_start >= 0x100000000 || bar_length == 0
		|| bar_length > u64(0x100000000) - bar_start
		|| table_physical < bar_start || table_length == 0 || table_length > 128
		|| table_physical - bar_start > bar_length
		|| table_length > bar_length - (table_physical - bar_start)
		|| table_physical > ~u64(0) - higher_half
		|| u64(table_mapping) != table_physical + higher_half {
		return pci_irq_invalid
	}
	devcore.freeze_bindings()
	defer { devcore.thaw_bindings() }
	mut owner := &devcore.Device(unsafe { nil })
	for index in 0 .. devcore.device_count() {
		candidate := devcore.device_at(index)
		if voidptr(candidate) == native_owner { owner = candidate; break }
	}
	if owner == unsafe { nil } || owner.bus != .pci || owner.pci == unsafe { nil }
		|| owner.state == .removed || owner.driver == unsafe { nil } {
		return pci_irq_no_device
	}
	if owner.removal_pending() { return pci_irq_busy }
	if owner.driver.remove_checked == unsafe { nil }
		|| owner.pci.header_type & 0x7f != 0 { return pci_irq_unsupported }
	if cpu_locals.len == 0 || katomic.load(&cpu_locals[0].online) == 0
		|| cpu_locals[0].lapic_id > 255 { return pci_irq_unsupported }
	bdf := (u32(owner.pci.bus) << 8) | (u32(owner.pci.slot) << 3) | u32(owner.pci.function)
	identity := (u32(owner.device) << 16) | u32(owner.vendor)
	actual, present := pci_irq_raw_read(bdf, 0, 4)
	if present != 0 { return present }
	if actual != identity || u16(identity) == 0xffff { return pci_irq_no_device }
	capabilities, cap_status := pci.capabilities_read(bdf, 0, pci_irq_capability_read)
	if cap_status != 0 { return pci_irq_io }
	capability := capabilities.msix_offset
	if capability == 0 { return pci_irq_unsupported }
	control, control_status := pci_irq_raw_read(bdf, capability + 2, 2)
	if control_status != 0 { return control_status }
	if control & 0x8000 != 0 { return pci_irq_busy }
	table_count := (control & 0x7ff) + 1
	if table_count > 8 || table_length != u64(table_count) * 16 {
		return pci_irq_unsupported
	}
	if capabilities.msi_offset != 0 {
		msi_control, status := pci_irq_raw_read(bdf, capabilities.msi_offset + 2, 2)
		if status != 0 { return status }
		if msi_control & 1 != 0 { return pci_irq_busy }
	}
	location, location_status := pci_irq_raw_read(bdf, capability + 4, 4)
	if location_status != 0 { return location_status }
	base, bar_status := pci_msix_bar_base(bdf, u8(location & 7))
	if bar_status != 0 { return bar_status }
	offset := u64(location & ~u32(7))
	if base != bar_start || offset > bar_length || table_length > bar_length - offset
		|| bar_start + offset != table_physical { return pci_irq_invalid }
	// The bounded 82574 profile places the table and pending-bit array in
	// one BAR. Validate the PBA's extent without ever accessing its contents.
	pba, pba_status := pci_irq_raw_read(bdf, capability + 8, 4)
	if pba_status != 0 { return pba_status }
	if pba & 7 != location & 7 { return pci_irq_unsupported }
	pba_offset := u64(pba & ~u32(7))
	if pba_offset > bar_length || u64(8) > bar_length - pba_offset
		|| (offset < pba_offset + 8 && pba_offset < offset + table_length) {
		return pci_irq_invalid
	}
	command, command_status := pci_irq_raw_read(bdf, 4, 2)
	if command_status != 0 { return command_status }
	if command & 2 == 0 { return pci_irq_invalid }
	mut selected := [3]u16{}
	for index := u32(0); index < count; index++ {
		entry := unsafe { entries[index] }
		if entry >= table_count { return pci_irq_invalid }
		for previous := u32(0); previous < index; previous++ {
			if selected[previous] == u16(entry) { return pci_irq_invalid }
		}
		selected[index] = u16(entry)
	}
	pci_irq_lock.acquire()
	defer { pci_irq_lock.release() }
	for index in int(vectorpool.first_vector) .. int(vectorpool.end_vector) {
		existing := unsafe { &pci_irq_slots[index] }
		if existing.occupied && (voidptr(existing.owner) == native_owner || existing.bdf == bdf) {
			return pci_irq_busy
		}
	}
	mut group := &PciMsixGroup(unsafe { nil })
	for index := u8(0); index < 8; index++ {
		mut candidate := unsafe { &pci_msix_groups[index] }
		if candidate.occupied || candidate.generation == (~u64(0) >> 8) { continue }
		generation := candidate.generation + 1
		unsafe {
			*candidate = PciMsixGroup{
				occupied: true
				index: index
				generation: generation
				owner: owner
				bdf: bdf
				identity: identity
				capability: capability
				table_address: table_mapping
				table_length: table_length
				count: count
				entries: selected
				original_intx_disabled: u16(command) & pci_irq_intx_disable != 0
			}
		}
		group = candidate
		break
	}
	if group == unsafe { nil } { return pci_irq_no_space }
	mut requests := [3]pcimsixcore.Request{}
	for index := u32(0); index < count; index++ {
		lease := idt.allocate_managed_vector(voidptr(pci_irq_interrupt)) or {
			return pci_msix_allocation_failed(mut group, pci_irq_no_space,
				group_handle, handles, irqs)
		}
		group.leases[index] = lease
		group.live_vectors |= u8(1) << index
		unsafe {
			pci_irq_slots[lease.vector] = PciIrqSlot{
				occupied: true
				lease: lease
				owner: owner
				bdf: bdf
				identity: identity
				mode: .msix
				msix_group: group
				msix_entry: selected[index]
			}
		}
		requests[index] = pcimsixcore.Request{
			table_index: selected[index]
			message: pcimsixcore.Message{
				address_low: u32(0xfee00000) | (cpu_locals[0].lapic_id << 12)
				address_high: 0
				data: (u32(1) << 14) | u32(lease.vector)
			}
		}
	}
	status := pcimsixcore.prepare(mut group.transaction, pcimsixcore.Config{
		context: voidptr(group)
		read: pci_msix_config_read
		write: pci_msix_config_write
	}, pcimsixcore.Table{
		context: voidptr(group)
		read: pci_msix_table_read
		write: pci_msix_table_write
	}, capability, requests, u16(count))
	if status != 0 {
		return pci_msix_allocation_failed(mut group, status, group_handle, handles, irqs)
	}
	pci_msix_write_outputs(group, group_handle, handles, irqs)
	return 0
}

@[export: 'vinix_linuxkpi_pci_msix_release']
fn pci_msix_release(handle u64) i32 {
	if !smp_boot_context() { return pci_irq_deadlock }
	pci_irq_lock.acquire()
	defer { pci_irq_lock.release() }
	mut group := pci_msix_lookup(handle) or { return pci_irq_invalid }
	return pci_msix_release_locked(mut group)
}
