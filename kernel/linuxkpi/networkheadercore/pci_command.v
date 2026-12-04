// SPDX-License-Identifier: GPL-2.0-only
@[translated]
module networkheadercore
#include "linuxkpi_pci_v_contract.h"

fn pci_enable_decoding(device &C.pci_dev, requested u16) i32 {
	unsafe {
	slot := pci_acquire(voidptr(device)) or { return -19 }
	defer { pci_put(slot) }
	flags := pci_enter()
	defer { pci_leave(flags) }
	if slot.phase != .preparing || slot.error != 0 || !slot.dma_owned { return -16 }
	power :=  &u32(C.vinix_stack_alloc(4)) 
	 C.memcpy(power, &device.current_state, 4) 
	if  *power  != 0 { return -95 }
	if slot.enabled == 0x7fffffff { return -75 }
	mut bits := u16(0)
	for i in 0 .. 6 {
		resource_flags := pci_ulong(device.resource[i].flags)
		if resource_flags & 0x100 != 0 { bits |= 1 }
		if resource_flags & 0x200 != 0 { bits |= 2 }
	}
	bits &= requested
	if bits == 0 { return -19 }
	status := C.vinix_linuxkpi_pci_native_command(slot.token, 0, bits | 0x400)
	if status != 0 { return status }
	 slot.enabled++; C.atomic_set(&device.enable_cnt, i32(slot.enabled)) 
	return 0

	}
}
@[export: 'pci_enable_device_mem']
pub fn pci_enable_device_mem(device &C.pci_dev) i32 {
	unsafe { return pci_enable_decoding(device, 2) 
	}
}
@[export: 'pci_enable_device_io']
pub fn pci_enable_device_io(device &C.pci_dev) i32 {
	unsafe { return pci_enable_decoding(device, 1) 
	}
}
@[export: 'pci_enable_device']
pub fn pci_enable_device(device &C.pci_dev) i32 {
	unsafe { return pci_enable_decoding(device, 3) 
	}
}

@[export: 'pci_disable_device']
pub fn pci_disable_device(device &C.pci_dev) {
	unsafe {
	slot := pci_acquire(voidptr(device)) or { C.WARN_ON_ONCE(true); return }
	defer { pci_put(slot) }
	flags := pci_enter()
	if slot.enabled == 0 { pci_leave(flags); return }
	if slot.enabled > 1 {
		 slot.enabled--; C.atomic_set(&device.enable_cnt, i32(slot.enabled)) 
		pci_leave(flags)
		return
	}
	status := C.vinix_linuxkpi_pci_native_command(slot.token, 7, 0x400)
	if status == 0 {
		 slot.enabled = 0; C.atomic_set(&device.enable_cnt, 0); device.is_busmaster = 0 
	}
	pci_leave(flags)
	if status != 0 { pci_record_error(slot, status); pci_poison_dma(slot) }

	}
}

@[export: 'pci_set_master']
pub fn pci_set_master(device &C.pci_dev) {
	unsafe {
		slot := pci_acquire(voidptr(device)) or { C.WARN_ON_ONCE(true); return }
		defer { pci_put(slot) }
		flags := pci_enter()
		allowed := slot.phase in [.preparing, .active] && slot.error == 0
			&& slot.dma_owned && slot.enabled != 0
		if !allowed {
			pci_leave(flags)
			pci_record_error(slot, -16)
			pci_poison_dma(slot)
			return
		}
		// The fence uses this same admission lock through its BME clear.
		status := C.vinix_linuxkpi_pci_native_command(slot.token, 0, 4 | 0x400)
		if status == 0 { device.is_busmaster = 1 }
		else if slot.error == 0 { slot.error = status }
		pci_leave(flags)
		if status != 0 { pci_poison_dma(slot); pci_network_fence(voidptr(slot)) }
	}
}
@[export: 'pci_clear_master']
pub fn pci_clear_master(device &C.pci_dev) {
	unsafe {
	slot := pci_acquire(voidptr(device)) or { C.WARN_ON_ONCE(true); return }
	defer { pci_put(slot) }
	status := C.vinix_linuxkpi_pci_native_command(slot.token, 4, 0)
	if status == 0 {  device.is_busmaster = 0  }
	else { pci_record_error(slot, status); pci_poison_dma(slot) }

	}
}
@[export: 'pci_intx']
pub fn pci_intx(device &C.pci_dev, enable i32) {
	unsafe {
	slot := pci_acquire(voidptr(device)) or { C.WARN_ON_ONCE(true); return }
	defer { pci_put(slot) }
	if enable != 0 { pci_record_error(slot, -95); C.WARN_ON_ONCE(true); return }
	status := C.vinix_linuxkpi_pci_native_command(slot.token, 0, 0x400)
	if status != 0 { pci_record_error(slot, status); pci_poison_dma(slot) }

	}
}
@[export: 'pci_dev_get']
pub fn pci_dev_get(device &C.pci_dev) &C.pci_dev {
	unsafe {
	if device !=  nil  && get_device( &device.dev ) !=  nil  { return device }
	return  nil 

	}
}
@[export: 'pci_dev_put']
pub fn pci_dev_put(device &C.pci_dev) {
	unsafe {
	if device !=  nil  { put_device( &device.dev ) }

	}
}
