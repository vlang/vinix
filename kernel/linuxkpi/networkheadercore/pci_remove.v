// SPDX-License-Identifier: GPL-2.0-only
@[translated]
module networkheadercore
#include "linuxkpi_pci_v_contract.h"
fn C.vinix_linuxkpi_network_device_open_failed(voidptr) bool
fn C.vinix_linuxkpi_network_device_prepare_remove(voidptr) bool

fn pci_remove_irq_fence(slot &PciBinding) i32 {
	unsafe {
	if !pci_irq_sleep_lock(slot) { return -35 }
	defer { pci_irq_sleep_unlock(slot) }
	flags := pci_enter()
	mut status := pci_irq_disable_all_locked(slot)
	pci_leave(flags)
	for i in 0 .. 3 {
		handle := slot.interrupts[i].handle
		if handle != 0 {
			drained := C.vinix_linuxkpi_pci_msi_synchronize(handle, 5000000000)
			if status == 0 { status = drained }
		}
	}
	return status

	}
}
fn pci_foreign_remove(context voidptr, foreign voidptr) i32 {
	unsafe {
	if foreign ==  nil  { return 0 }
	mut slot :=  &PciBinding(foreign) 
	flags := pci_enter()
	mut known := false
	for i in 0 .. 8 {
		if foreign == voidptr( &pci_facade_bindings[i] )
			&& pci_facade_bindings[i].phase != .free { known = true; break }
	}
	if !known || slot.device.driver !=  &C.pci_driver(context)  {
		pci_leave(flags); return -19
	}
	slot.phase = .closing
	poisoned := slot.config_poisoned || slot.irq_quarantined
	pci_leave(flags)
	if poisoned { pci_network_fence(foreign); return -5 }
	irq_status := pci_remove_irq_fence(slot)
	if irq_status != 0 { pci_record_error(slot, irq_status); return irq_status }
	if slot.config_touched {
		command := C.vinix_linuxkpi_pci_native_command(slot.token, 4, 0x400)
		if command != 0 { pci_record_error(slot, command); return command }
	}

	if slot.netdev !=  nil  && C.vinix_linuxkpi_network_device_open_failed(slot.netdev) {
		// BME readback is not a DMA completion proof for an unsuccessful open.
		pci_poison_dma(slot)
		return -5
	}
	if slot.original_probed && !slot.original_removed {
		// Stop new native submissions, then let original remove cancel its
		// workers before unregister performs ndo_stop and frees the rings.
		// The helper releases RTNL before remove may wait for those workers.
		if !C.vinix_linuxkpi_network_device_prepare_remove(slot.netdev) { return -16 }
		slot.device.driver.remove( &slot.device )
		slot.original_removed = true
	}
	if slot.netdev !=  nil  {
		// The facade retains a scalar release/stop proof; never dereference
		// the original net_device after its driver's remove has returned.
		if !C.vinix_linuxkpi_network_device_released(slot.netdev) { return -16 }
		slot.stopped = true
	}
	// A void Linux cleanup may have quarantined ownership during remove.
	check := pci_enter()
	unsafe_now := slot.irq_quarantined || slot.config_poisoned || pci_irq_registered_locked(slot)
	pci_leave(check)
	if unsafe_now { return -5 }
	released := pci_release_interrupts(slot)
	if released != 0 { return released }
	if slot.dma_owned {
		close := dma_begin_close( &slot.device.dev )
		if close != 0 { return close }
		// Probe-only unwind issues no descriptor DMA. After a successful
		// probe require the never-opened or successful-stop release proof.
		if slot.original_probed && !slot.stopped { return -16 }
		drained := dma_finish_close( &slot.device.dev , true)
		if drained != 0 { return drained }
		slot.dma_owned = false
	}
	final_flags := pci_enter()
	if slot.users != 0 || slot.irq_busy || pci_irq_owned_locked(slot)
		|| slot.msix_group != 0 || slot.msix_table != nil {
		pci_leave(final_flags)
		return -16
	}
	slot.phase = .retired
	slot.native_owner =  nil 
	slot.token = 0
	
		C.list_del_init(&slot.device.bus_list)
		slot.device.driver = nil
		slot.device.dev.driver = nil
	
	pci_leave(final_flags)
	// These real original-device references may outlive native binding.
	// Their release callbacks retire static backing only after the last put.
	put_device( &slot.device.dev )
	put_device( &slot.bus.dev )
	return 0

	}
}


