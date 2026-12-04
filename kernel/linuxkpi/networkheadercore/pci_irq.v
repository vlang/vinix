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
	if owned && dma_quarantine( &slot.device.dev ) != 0 {
		// Quarantine cannot revoke a release already in flight.
		C.vinix_linuxkpi_pci_native_fatal()
	}

	}
}
fn pci_irq_acquire(irq u32) ?&PciBinding {
	unsafe {
	flags := pci_enter()
	defer { pci_leave(flags) }
	for i in 0 .. 8 {
		mut slot :=  &pci_facade_bindings[i] 
		if slot.phase in [.free, .retired] || slot.msi_handle == 0 || slot.msi_irq != irq { continue }
		if slot.users == ~u32(0) { return none }
		slot.users++
		return slot
	}
	return none

	}
}
fn pci_original_irq(irq u32, context voidptr) i32 {
	unsafe {
	slot :=  &PciBinding(context) 
	flags := pci_enter()
	handler := slot.irq_handler
	argument := slot.irq_argument
	registered := slot.irq_registered && slot.phase in [.preparing, .active] && slot.error == 0
	if slot.irq_entries != ~u32(0) { slot.irq_entries++ }
	if registered && handler != nil {
		if slot.irq_invoked != ~u32(0) { slot.irq_invoked++ }
	} else if slot.irq_reject_flags == 0 {
		// Capture only the first rejected admission; never print in an IRQ.
		if !slot.irq_registered { slot.irq_reject_flags |= 1 }
		if slot.phase !in [.preparing, .active] { slot.irq_reject_flags |= 2 }
		if slot.error != 0 { slot.irq_reject_flags |= 4 }
		if handler == nil { slot.irq_reject_flags |= 8 }
		slot.irq_reject_phase = u32(slot.phase)
		slot.irq_reject_error = slot.error
	}
	pci_leave(flags)
	if !registered || handler ==  nil  { return 0 }
	result :=  &C.vnp_irq_return(C.vinix_stack_alloc(4)) 
	native_result :=  &i32(C.vinix_stack_alloc(4)) 
	 *result = handler(i32(irq), argument); C.memcpy(native_result, result, 4); return *native_result 

	}
}

// Called only after activation fails, with the PCI owner still retained.
// free_irq keeps this last registration's counters; a rejected legacy request
// cannot replace the MSI test's evidence. All formatting happens outside IRQs
// and after releasing the PCI guard.
fn pci_irq_report_failure(slot &PciBinding) {
	flags := pci_enter()
	bdf := (u32(slot.bus.number) << 8) | slot.device.devfn
	registration := slot.irq_registration
	entries := slot.irq_entries
	invoked := slot.irq_invoked
	reject_flags := slot.irq_reject_flags
	reject_phase := slot.irq_reject_phase
	reject_error := slot.irq_reject_error
	pci_leave(flags)
	C._printk(c'\x01\x33linuxkpi: e1000e IRQ 0000:%02x:%02x.%u registration=%u entries=%u invoked=%u reject=0x%x reject_phase=%u reject_error=%d\n',
		bdf >> 8, (bdf >> 3) & 31, bdf & 7, registration, entries, invoked,
		reject_flags, reject_phase, reject_error)
}

fn pci_irq_sleep_lock(slot &PciBinding) bool {
	unsafe {
	if !C.vinix_linuxkpi_pci_native_may_wait() { return false }
	C.mutex_lock( &slot.irq_mutex )
	return true

	}
}
fn pci_irq_sleep_unlock(slot &PciBinding) {
	unsafe { C.mutex_unlock( &slot.irq_mutex ) 
	}
}

@[export: 'pci_enable_msi']
pub fn pci_enable_msi(device &C.pci_dev) i32 {
	unsafe {
	slot := pci_acquire(voidptr(device)) or { return -19 }
	defer { pci_put(slot) }
	if !pci_irq_sleep_lock(slot) { return -35 }
	defer { pci_irq_sleep_unlock(slot) }
	flags := pci_enter()
	if slot.phase != .preparing || slot.msi_handle != 0 || slot.irq_busy
		|| slot.error != 0 || device.msix_enabled != 0 {
		pci_leave(flags); return -16
	}
	 slot.irq_busy = true 
	pci_leave(flags)
	outputs :=  &u64(C.vinix_stack_alloc(16)) 
	irq_output :=  &u32(outputs + 1) 
	 *outputs = 0; *irq_output = 0 
	status := C.vinix_linuxkpi_pci_msi_allocate(slot.native_owner, outputs, irq_output)
	handle :=  *outputs 
	irq :=  *irq_output 
	finish := pci_enter()
	
		slot.irq_busy = false
		slot.msi_handle = handle
		slot.msi_irq = irq
		if status == 0 { device.msi_enabled = 1; device.irq = irq }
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
	if slot.msi_handle == 0 { pci_leave(flags); return 0 }
	if slot.irq_busy || slot.irq_registered { pci_leave(flags); return -16 }
	 slot.irq_busy = true 
	handle := slot.msi_handle
	pci_leave(flags)
	status := C.vinix_linuxkpi_pci_msi_release(handle)
	finish := pci_enter()
	
		slot.irq_busy = false
		if status == 0 {
			slot.msi_handle = 0
			slot.msi_irq = 0
			slot.device.msi_enabled = 0
			slot.device.irq = 0
		}
	
	pci_leave(finish)
	return status

	}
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
@[export: 'pci_enable_msix_range']
pub fn pci_enable_msix_range(device &C.pci_dev, entries &C.msix_entry, minimum i32, maximum i32) i32 {
	unsafe {
	if minimum < 1 || maximum < minimum { return -22 }
	return -95

	}
}
@[export: 'pci_disable_msix']
pub fn pci_disable_msix(device &C.pci_dev) {
	unsafe {
	if device !=  nil  && device.msix_enabled != 0 { C.WARN_ON_ONCE(true) }

	}
}

fn pci_reject_irq_argument(argument voidptr) {
	unsafe {
	flags := pci_enter()
	mut found := &PciBinding( nil )
	for i in 0 .. 8 {
		mut slot :=  &pci_facade_bindings[i] 
		if slot.phase in [.preparing, .active, .closing] && slot.netdev == argument
			&& argument !=  nil  && slot.users != ~u32(0) {
			slot.users++
			found = slot
			break
		}
	}
	pci_leave(flags)
	if found !=  nil  {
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
	handler_source :=  &C.vnp_irq_handler(C.vinix_stack_alloc(8)) 
	thread_source :=  &C.vnp_irq_handler(C.vinix_stack_alloc(8)) 
	original_slot :=  &PciLinuxIrq(C.vinix_stack_alloc(8)) 
	threaded_slot :=  &voidptr(C.vinix_stack_alloc(8)) 
	
		*handler_source = handler
		*thread_source = thread
		C.memcpy(original_slot, handler_source, 8)
		C.memcpy(threaded_slot, thread_source, 8)
	
	original :=  *original_slot 
	threaded :=  *threaded_slot 
	if original ==  nil  || threaded !=  nil  || pci_ulong(flags) != 0 {
		pci_reject_irq_argument(argument)
		return -95
	}
	slot := pci_irq_acquire(irq) or { pci_reject_irq_argument(argument); return -19 }
	defer { pci_put(slot) }
	if !pci_irq_sleep_lock(slot) { pci_network_fence(voidptr(slot)); pci_poison_dma(slot); return -35 }
	defer { pci_irq_sleep_unlock(slot) }
	locked := pci_enter()
	if slot.irq_registered || slot.irq_busy || slot.phase !in [.preparing, .active]
		|| slot.error != 0 || slot.irq_quarantined {
		pci_leave(locked)
		pci_record_error(slot, -16)
		pci_network_fence(voidptr(slot))
		pci_poison_dma(slot)
		return -16
	}
	
		if slot.irq_registration != ~u32(0) { slot.irq_registration++ }
		slot.irq_entries = 0
		slot.irq_invoked = 0
		slot.irq_reject_flags = 0
		slot.irq_reject_phase = 0
		slot.irq_reject_error = 0
		slot.irq_busy = true
		slot.irq_registered = true
		slot.irq_handler = original
		slot.irq_argument = argument
		slot.irq_name = name
	
	// No-wait native entry is safe under this IRQ-save admission lock.
	status := C.vinix_linuxkpi_pci_msi_request_atomic(slot.msi_handle, voidptr(pci_original_irq), voidptr(slot), 0)
	
		slot.irq_busy = false
		if status != 0 {
			slot.irq_registered = false
			slot.irq_handler = nil
			slot.irq_argument = nil
			slot.irq_name = nil
		}
	
	pci_leave(locked)
	if status != 0 {
		// Native request rollback has unpublished its callback. Preserve the
		// handle even on error; prevent the Linux unwind freeing live DMA.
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
	slot := pci_irq_acquire(irq) or { C.WARN_ON_ONCE(true); return  nil  }
	defer { pci_put(slot) }
	if !pci_irq_sleep_lock(slot) { C.vinix_linuxkpi_pci_native_fatal() }
	defer { pci_irq_sleep_unlock(slot) }
	flags := pci_enter()
	if !slot.irq_registered || slot.irq_argument != argument {
		pci_leave(flags); C.WARN_ON_ONCE(true); return  nil 
	}
	 slot.irq_busy = true 
	name := slot.irq_name
	handle := slot.msi_handle
	pci_leave(flags)
	status := C.vinix_linuxkpi_pci_msi_free_irq(handle, voidptr(slot), 5000000000)
	if status != 0 {
		// A Linux void-style unwind can now free its dev_id/netdev. Retain
		// native DMA backing, then drain and unpublish the callback first.
		pci_record_error(slot, status)
		pci_poison_dma(slot)
		pci_network_fence(voidptr(slot))
		if C.vinix_linuxkpi_pci_msi_quarantine_detach(handle, voidptr(slot), 5000000000) != 0 {
			C.vinix_linuxkpi_pci_native_fatal()
		}
	}
	finish := pci_enter()
	
		slot.irq_registered = false
		slot.irq_handler = nil
		slot.irq_argument = nil
		slot.irq_name = nil
		slot.irq_busy = false
	
	pci_leave(finish)
	return  &C.vnp_const_void(name) 

	}
}

@[export: 'synchronize_irq']
pub fn synchronize_irq(irq u32) {
	unsafe {
	slot := pci_irq_acquire(irq) or { C.WARN_ON_ONCE(true); return }
	defer { pci_put(slot) }
	if !pci_irq_sleep_lock(slot) { C.vinix_linuxkpi_pci_native_fatal() }
	defer { pci_irq_sleep_unlock(slot) }
	if C.vinix_linuxkpi_pci_msi_synchronize(slot.msi_handle, 5000000000) != 0 {
		pci_poison_dma(slot)
		C.vinix_linuxkpi_pci_native_fatal()
	}

	}
}

fn pci_disable_owned(slot &PciBinding) {
	unsafe {
	status := C.vinix_linuxkpi_pci_msi_disable(slot.msi_handle)
	if status != 0 {
		pci_record_error(slot, status)
		pci_poison_dma(slot)
		pci_network_fence(voidptr(slot))
	}

	}
}
@[export: 'disable_irq_nosync']
pub fn disable_irq_nosync(irq u32) {
	unsafe {
	slot := pci_irq_acquire(irq) or { C.WARN_ON_ONCE(true); return }
	defer { pci_put(slot) }
	pci_disable_owned(slot)

	}
}
@[export: 'disable_irq']
pub fn disable_irq(irq u32) {
	unsafe {
	slot := pci_irq_acquire(irq) or { C.WARN_ON_ONCE(true); return }
	defer { pci_put(slot) }
	if !pci_irq_sleep_lock(slot) { C.vinix_linuxkpi_pci_native_fatal() }
	defer { pci_irq_sleep_unlock(slot) }
	pci_disable_owned(slot)
	if C.vinix_linuxkpi_pci_msi_synchronize(slot.msi_handle, 5000000000) != 0 {
		pci_poison_dma(slot)
		C.vinix_linuxkpi_pci_native_fatal()
	}

	}
}
@[export: 'enable_irq']
pub fn enable_irq(irq u32) {
	unsafe {
		slot := pci_irq_acquire(irq) or { C.WARN_ON_ONCE(true); return }
		defer { pci_put(slot) }
		flags := pci_enter()
		allowed := slot.phase in [.preparing, .active] && slot.error == 0 && !slot.irq_quarantined
		status := if allowed { C.vinix_linuxkpi_pci_msi_enable(slot.msi_handle) } else { i32(-16) }
		if status != 0 && slot.error == 0 { slot.error = status }
		pci_leave(flags)
		if status != 0 { pci_poison_dma(slot); pci_network_fence(voidptr(slot)) }
	}
}

