// SPDX-License-Identifier: GPL-2.0-only
// Original irq_handler_t calls are isolated from the scalar native ABI.
@[translated]
module networkheadercore
#include "linuxkpi_pci_v_contract.h"
fn C.vinix_linuxkpi_pci_msi_allocate(voidptr, &u64, &u32) i32
fn C.vinix_linuxkpi_pci_msi_request(u64, voidptr, voidptr, u64) i32
fn C.vinix_linuxkpi_pci_msi_request_atomic(u64, voidptr, voidptr, u64) i32
fn C.vinix_linuxkpi_pci_msi_disable(u64) i32
fn C.vinix_linuxkpi_pci_msi_enable(u64) i32
fn C.vinix_linuxkpi_pci_msi_synchronize(u64, u64) i32
fn C.vinix_linuxkpi_pci_msi_free_irq(u64, voidptr, u64) i32
fn C.vinix_linuxkpi_pci_msi_release(u64) i32
fn C.vinix_linuxkpi_pci_msi_quarantine_detach(u64, voidptr, u64) i32

fn pci_poison_dma(slot &PciBinding) {
	unsafe {
		flags := pci_enter()
		slot.irq_quarantined = true
		owned := slot.dma_owned
		pci_leave(flags)
		if owned && dma_quarantine(&slot.device.dev) != 0 {
			C.vinix_linuxkpi_pci_native_fatal()
		}
	}
}

// An acquired reference pins the owner; its fixed vector records never move.
fn pci_irq_index_locked(slot &PciBinding, irq u32) int {
	for i in 0 .. 3 {
		// The loop is bounded by the fixed record count; freestanding V
		// must not import the general runtime's fixed-array bounds helper.
		unsafe {
			if slot.interrupts[i].handle != 0 && slot.interrupts[i].irq == irq { return i }
		}
	}
	return -1
}
fn pci_irq_owned_locked(slot &PciBinding) bool {
	for i in 0 .. 3 {
		if unsafe { slot.interrupts[i].handle } != 0 { return true }
	}
	return false
}
fn pci_irq_registered_locked(slot &PciBinding) bool {
	for i in 0 .. 3 {
		if unsafe { slot.interrupts[i].registered } { return true }
	}
	return false
}
fn pci_irq_acquire(irq u32) ?PciIrqReference {
	unsafe {
		flags := pci_enter()
		defer { pci_leave(flags) }
		for i in 0 .. 8 {
			slot := &pci_facade_bindings[i]
			if slot.phase in [.free, .retired] { continue }
			index := pci_irq_index_locked(slot, irq)
			if index < 0 || index >= 3 { continue }
			if slot.users == ~u32(0) { return none }
			slot.users++
			return PciIrqReference{owner: slot, index: index}
		}
		return none
	}
}

fn pci_original_irq(irq u32, context voidptr) i32 {
	unsafe {
		slot := &PciBinding(context)
		flags := pci_enter()
		index := pci_irq_index_locked(slot, irq)
		if index < 0 { pci_leave(flags); return 0 }
		record := &slot.interrupts[index]
		handler := record.handler
		argument := record.argument
		registered := record.registered && slot.phase in [.preparing, .active] && slot.error == 0
		if record.entries != ~u32(0) { record.entries++ }
		if registered && handler != nil {
			if record.invoked != ~u32(0) { record.invoked++ }
		} else if record.reject_flags == 0 {
			if !record.registered { record.reject_flags |= 1 }
			if slot.phase !in [.preparing, .active] { record.reject_flags |= 2 }
			if slot.error != 0 { record.reject_flags |= 4 }
			if handler == nil { record.reject_flags |= 8 }
			record.reject_phase = u32(slot.phase)
			record.reject_error = slot.error
		}
		pci_leave(flags)
		if !registered || handler == nil { return 0 }
		result := &C.vnp_irq_return(C.vinix_stack_alloc(4))
		native_result := &i32(C.vinix_stack_alloc(4))
		*result = handler(i32(irq), argument)
		C.memcpy(native_result, result, 4)
		return *native_result
	}
}

// Keep evidence across free_irq; print only after activation fails, unlocked.
fn pci_irq_report_failure(slot &PciBinding) {
	for i in 0 .. 3 {
		flags := pci_enter()
		bdf := (u32(slot.bus.number) << 8) | slot.device.devfn
		record := unsafe { slot.interrupts[i] }
		pci_leave(flags)
		if record.registration == 0 && record.handle == 0 { continue }
		C._printk(c'\x01\x33linuxkpi: e1000e IRQ 0000:%02x:%02x.%u index=%u registration=%u entries=%u invoked=%u reject=0x%x reject_phase=%u reject_error=%d\n',
			bdf >> 8, (bdf >> 3) & 31, bdf & 7, u32(i), record.registration,
			record.entries, record.invoked, record.reject_flags, record.reject_phase, record.reject_error)
	}
}

fn pci_irq_sleep_lock(slot &PciBinding) bool {
	if !C.vinix_linuxkpi_pci_native_may_wait() { return false }
	C.mutex_lock(unsafe { &slot.irq_mutex })
	return true
}
fn pci_irq_sleep_unlock(slot &PciBinding) {
	C.mutex_unlock(unsafe { &slot.irq_mutex })
}

// Nonwaiting fence under the PCI guard. Attempt every registered vector even
// when one hardware operation fails, preserving the first failure status.
fn pci_irq_disable_all_locked(slot &PciBinding) i32 {
	mut status := i32(0)
	for i in 0 .. 3 {
		record := unsafe { slot.interrupts[i] }
		if !record.registered { continue }
		result := C.vinix_linuxkpi_pci_msi_disable(record.handle)
		if status == 0 { status = result }
	}
	return status
}

@[export: 'pci_enable_msi']
pub fn pci_enable_msi(device &C.pci_dev) i32 {
	unsafe {
		slot := pci_acquire(voidptr(device)) or { return -19 }
		defer { pci_put(slot) }
		if !pci_irq_sleep_lock(slot) { return -35 }
		defer { pci_irq_sleep_unlock(slot) }
		flags := pci_enter()
		if slot.phase != .preparing || pci_irq_owned_locked(slot) || slot.msix_group != 0
			|| slot.irq_busy || slot.error != 0 || device.msix_enabled != 0 {
			pci_leave(flags)
			return -16
		}
		slot.irq_busy = true
		pci_leave(flags)
		outputs := &u64(C.vinix_stack_alloc(16))
		irq_output := &u32(outputs + 1)
		*outputs = 0
		*irq_output = 0
		status := C.vinix_linuxkpi_pci_msi_allocate(slot.native_owner, outputs, irq_output)
		finish := pci_enter()
		slot.irq_busy = false
		slot.interrupts[0].handle = *outputs
		slot.interrupts[0].irq = *irq_output
		if status == 0 { device.msi_enabled = 1; device.irq = *irq_output }
		if status != 0 && slot.error == 0 { slot.error = status }
		pci_leave(finish)
		return status
	}
}

fn pci_release_msi(slot &PciBinding) i32 {
	unsafe {
		if !pci_irq_sleep_lock(slot) { return -35 }
		defer { pci_irq_sleep_unlock(slot) }
		flags := pci_enter()
		if slot.msix_group != 0 || slot.interrupts[1].handle != 0 || slot.interrupts[2].handle != 0 {
			pci_leave(flags)
			return -16
		}
		handle := slot.interrupts[0].handle
		if handle == 0 { pci_leave(flags); return 0 }
		if slot.irq_busy || pci_irq_registered_locked(slot) { pci_leave(flags); return -16 }
		slot.irq_busy = true
		pci_leave(flags)
		status := C.vinix_linuxkpi_pci_msi_release(handle)
		finish := pci_enter()
		slot.irq_busy = false
		if status == 0 {
			slot.interrupts[0].handle = 0
			slot.interrupts[0].irq = 0
			slot.device.msi_enabled = 0
			slot.device.irq = 0
		}
		pci_leave(finish)
		return status
	}
}

fn pci_release_interrupts(slot &PciBinding) i32 {
	flags := pci_enter()
	msix := slot.msix_group != 0
	pci_leave(flags)
	return if msix { pci_release_msix(slot) } else { pci_release_msi(slot) }
}

@[export: 'pci_disable_msi']
pub fn pci_disable_msi(device &C.pci_dev) {
	unsafe {
		slot := pci_acquire(voidptr(device)) or { C.WARN_ON_ONCE(true); return }
		defer { pci_put(slot) }
		status := pci_release_msi(slot)
		if status != 0 {
			pci_probe_failure((u32(slot.bus.number) << 8) | slot.device.devfn,
				slot.token, c'msi-release', status)
			pci_record_error(slot, status)
			pci_poison_dma(slot)
			C.WARN_ON_ONCE(true)
		}
	}
}

fn pci_reject_irq_argument(argument voidptr) {
	unsafe {
		flags := pci_enter()
		mut found := &PciBinding(nil)
		for i in 0 .. 8 {
			slot := &pci_facade_bindings[i]
			if slot.phase in [.preparing, .active, .closing] && slot.netdev == argument
				&& argument != nil && slot.users != ~u32(0) {
				slot.users++
				found = slot
				break
			}
		}
		pci_leave(flags)
		if found != nil {
			pci_network_fence(voidptr(found))
			pci_poison_dma(found)
			pci_put(found)
		}
	}
}

@[export: 'request_threaded_irq']
pub fn request_threaded_irq(irq u32, handler C.vnp_irq_handler, thread C.vnp_irq_handler,
	flags C.vnp_ulong, name &C.vnp_const_char, argument voidptr) i32 {
	unsafe {
		handler_source := &C.vnp_irq_handler(C.vinix_stack_alloc(8))
		thread_source := &C.vnp_irq_handler(C.vinix_stack_alloc(8))
		original_slot := &PciLinuxIrq(C.vinix_stack_alloc(8))
		threaded_slot := &voidptr(C.vinix_stack_alloc(8))
		*handler_source = handler
		*thread_source = thread
		C.memcpy(original_slot, handler_source, 8)
		C.memcpy(threaded_slot, thread_source, 8)
		original := *original_slot
		threaded := *threaded_slot
		if original == nil || threaded != nil || pci_ulong(flags) != 0 {
			pci_reject_irq_argument(argument)
			return -95
		}
		reference := pci_irq_acquire(irq) or { pci_reject_irq_argument(argument); return -19 }
		slot := reference.owner
		defer { pci_put(slot) }
		if !pci_irq_sleep_lock(slot) { pci_network_fence(voidptr(slot)); pci_poison_dma(slot); return -35 }
		defer { pci_irq_sleep_unlock(slot) }
		locked := pci_enter()
		record := &slot.interrupts[reference.index]
		if record.registered || record.handle == 0 || record.irq != irq || slot.irq_busy
			|| slot.phase !in [.preparing, .active] || slot.error != 0 || slot.irq_quarantined {
			pci_leave(locked)
			pci_record_error(slot, -16)
			pci_network_fence(voidptr(slot))
			pci_poison_dma(slot)
			return -16
		}
		if record.registration != ~u32(0) { record.registration++ }
		record.entries = 0
		record.invoked = 0
		record.reject_flags = 0
		record.reject_phase = 0
		record.reject_error = 0
		slot.irq_busy = true
		record.registered = true
		record.handler = original
		record.argument = argument
		record.name = name
		status := C.vinix_linuxkpi_pci_msi_request_atomic(record.handle,
			voidptr(pci_original_irq), voidptr(slot), 0)
		slot.irq_busy = false
		if status != 0 {
			record.registered = false
			record.handler = nil
			record.argument = nil
			record.name = nil
		}
		pci_leave(locked)
		if status != 0 {
			pci_record_error(slot, status)
			pci_network_fence(voidptr(slot))
			pci_poison_dma(slot)
		}
		return status
	}
}

@[export: 'free_irq']
pub fn free_irq(irq u32, argument voidptr) &C.vnp_const_void {
	unsafe {
		reference := pci_irq_acquire(irq) or { C.WARN_ON_ONCE(true); return nil }
		slot := reference.owner
		defer { pci_put(slot) }
		if !pci_irq_sleep_lock(slot) { C.vinix_linuxkpi_pci_native_fatal() }
		defer { pci_irq_sleep_unlock(slot) }
		flags := pci_enter()
		record := &slot.interrupts[reference.index]
		if !record.registered || record.argument != argument || record.irq != irq {
			pci_leave(flags)
			C.WARN_ON_ONCE(true)
			return nil
		}
		slot.irq_busy = true
		name := record.name
		handle := record.handle
		pci_leave(flags)
		status := C.vinix_linuxkpi_pci_msi_free_irq(handle, voidptr(slot), 5000000000)
		if status != 0 {
			pci_record_error(slot, status)
			pci_poison_dma(slot)
			pci_network_fence(voidptr(slot))
			if C.vinix_linuxkpi_pci_msi_quarantine_detach(handle, voidptr(slot), 5000000000) != 0 {
				C.vinix_linuxkpi_pci_native_fatal()
			}
		}
		finish := pci_enter()
		record.registered = false
		record.handler = nil
		record.argument = nil
		record.name = nil
		slot.irq_busy = false
		pci_leave(finish)
		return &C.vnp_const_void(name)
	}
}

@[export: 'synchronize_irq']
pub fn synchronize_irq(irq u32) {
	unsafe {
		reference := pci_irq_acquire(irq) or { C.WARN_ON_ONCE(true); return }
		slot := reference.owner
		defer { pci_put(slot) }
		if !pci_irq_sleep_lock(slot) { C.vinix_linuxkpi_pci_native_fatal() }
		defer { pci_irq_sleep_unlock(slot) }
		if C.vinix_linuxkpi_pci_msi_synchronize(slot.interrupts[reference.index].handle, 5000000000) != 0 {
			pci_poison_dma(slot)
			C.vinix_linuxkpi_pci_native_fatal()
		}
	}
}

fn pci_disable_owned(slot &PciBinding, index int) {
	if index < 0 || index >= 3 { C.vinix_linuxkpi_pci_native_fatal(); return }
	handle := unsafe { slot.interrupts[index].handle }
	status := C.vinix_linuxkpi_pci_msi_disable(handle)
	if status != 0 {
		pci_record_error(slot, status)
		pci_poison_dma(slot)
		pci_network_fence(voidptr(slot))
	}
}

@[export: 'disable_irq_nosync']
pub fn disable_irq_nosync(irq u32) {
	reference := pci_irq_acquire(irq) or { C.WARN_ON_ONCE(true); return }
	defer { pci_put(reference.owner) }
	pci_disable_owned(reference.owner, reference.index)
}

@[export: 'disable_irq']
pub fn disable_irq(irq u32) {
	reference := pci_irq_acquire(irq) or { C.WARN_ON_ONCE(true); return }
	slot := reference.owner
	defer { pci_put(slot) }
	if !pci_irq_sleep_lock(slot) { C.vinix_linuxkpi_pci_native_fatal() }
	defer { pci_irq_sleep_unlock(slot) }
	pci_disable_owned(slot, reference.index)
	if reference.index < 0 || reference.index >= 3 { C.vinix_linuxkpi_pci_native_fatal(); return }
	handle := unsafe { slot.interrupts[reference.index].handle }
	if C.vinix_linuxkpi_pci_msi_synchronize(handle, 5000000000) != 0 {
		pci_poison_dma(slot)
		C.vinix_linuxkpi_pci_native_fatal()
	}
}

@[export: 'enable_irq']
pub fn enable_irq(irq u32) {
	unsafe {
		reference := pci_irq_acquire(irq) or { C.WARN_ON_ONCE(true); return }
		slot := reference.owner
		defer { pci_put(slot) }
		flags := pci_enter()
		allowed := slot.phase in [.preparing, .active] && slot.error == 0 && !slot.irq_quarantined
		status := if allowed {
			C.vinix_linuxkpi_pci_msi_enable(slot.interrupts[reference.index].handle)
		} else { i32(-16) }
		if status != 0 && slot.error == 0 { slot.error = status }
		pci_leave(flags)
		if status != 0 { pci_poison_dma(slot); pci_network_fence(voidptr(slot)) }
	}
}
