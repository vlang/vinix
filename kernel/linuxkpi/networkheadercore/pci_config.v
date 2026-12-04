// SPDX-License-Identifier: GPL-2.0-only
@[translated]
module networkheadercore
#include "linuxkpi_pci_v_contract.h"

fn pci_config_read(device voidptr, where i32, width u32, output &u32) i32 {
	unsafe {
	if output ==  nil  || where < 0 || u32(where) > 256 - width
		|| u32(where) & (width - 1) != 0 { return 0x87 }
	slot := pci_acquire(device) or { return 0x86 }
	defer { pci_put(slot) }
	status := C.vinix_linuxkpi_pci_native_read(slot.token, u32(where), width, output)
	return if status == 0 { i32(0) } else { i32(0x86) }

	}
}
fn pci_config_write(device voidptr, where i32, width u32, value u32) i32 {
	unsafe {
		if where < 0 || u32(where) > 256 - width || u32(where) & (width - 1) != 0 { return 0x87 }
		slot := pci_acquire(device) or { return 0x86 }
		defer { pci_put(slot) }
		flags := pci_enter()
		if where == 4 && value & 4 != 0 {
			allowed := slot.phase in [.preparing, .active] && slot.error == 0 && slot.dma_owned
			if !allowed { pci_leave(flags); return 0x88 }
		}
		status := C.vinix_linuxkpi_pci_native_write(slot.token, u32(where), width, value)
		if status != 0 && slot.error == 0 { slot.error = status }
		pci_leave(flags)
		if status != 0 { pci_network_fence(voidptr(slot)); pci_poison_dma(slot) }
		return if status == 0 { i32(0) } else { i32(0x88) }
	}
}
@[export: 'pci_read_config_byte']
pub fn pci_read_config_byte(device &C.vnp_const_pci_dev, where i32, output &u8) i32 {
	unsafe {
	if output ==  nil  { return 0x87 }
	value :=  &u32(C.vinix_stack_alloc(4)) 
	 *value = ~u32(0) 
	status := pci_config_read(voidptr(device), where, 1, value)
	 *output = u8(*value) 
	return status

	}
}
@[export: 'pci_write_config_byte']
pub fn pci_write_config_byte(device &C.vnp_const_pci_dev, where i32, value u8) i32 {
	unsafe {
	return pci_config_write(voidptr(device), where, 1, u32(value))

	}
}

@[export: 'pci_read_config_word']
pub fn pci_read_config_word(device &C.vnp_const_pci_dev, where i32, output &u16) i32 {
	unsafe {
	if output ==  nil  { return 0x87 }
	value :=  &u32(C.vinix_stack_alloc(4)) 
	 *value = ~u32(0) 
	status := pci_config_read(voidptr(device), where, 2, value)
	 *output = u16(*value) 
	return status

	}
}
@[export: 'pci_write_config_word']
pub fn pci_write_config_word(device &C.vnp_const_pci_dev, where i32, value u16) i32 {
	unsafe {
	return pci_config_write(voidptr(device), where, 2, u32(value))

	}
}

@[export: 'pci_read_config_dword']
pub fn pci_read_config_dword(device &C.vnp_const_pci_dev, where i32, output &u32) i32 {
	unsafe {
	if output ==  nil  { return 0x87 }
	value :=  &u32(C.vinix_stack_alloc(4)) 
	 *value = ~u32(0) 
	status := pci_config_read(voidptr(device), where, 4, value)
	 *output = u32(*value) 
	return status

	}
}
@[export: 'pci_write_config_dword']
pub fn pci_write_config_dword(device &C.vnp_const_pci_dev, where i32, value u32) i32 {
	unsafe {
	return pci_config_write(voidptr(device), where, 4, u32(value))

	}
}

@[export: 'pci_find_capability']
pub fn pci_find_capability(device &C.pci_dev, capability i32) u8 {
	unsafe {
	if capability <= 0 || capability > 255 { return 0 }
	slot := pci_acquire(voidptr(device)) or { return 0 }
	defer { pci_put(slot) }
	status_word, status := pci_raw_read(slot, 6, 2)
	if status != 0 || status_word & 0x10 == 0 { return 0 }
	first, first_status := pci_raw_read(slot, 0x34, 1)
	if first_status != 0 { return 0 }
	mut position := first
	mut visited := [64]bool{}
	for position != 0 {
		if position < 0x40 || position > 0xfc || position & 3 != 0 || visited[position >> 2] { return 0 }
		visited[position >> 2] = true
		header, rc := pci_raw_read(slot, position, 2)
		if rc != 0 { return 0 }
		if u8(header) == u8(capability) { return u8(position) }
		position = (header >> 8) & 0xff
	}
	return 0

	}
}
@[export: 'pci_find_ext_capability']
pub fn pci_find_ext_capability(device &C.pci_dev, capability i32) u16 {
	unsafe {
	// cfg_size=256 is authoritative for this transport; no extended aperture.
	return 0

	}
}
@[export: 'pci_device_is_present']
pub fn pci_device_is_present(device &C.pci_dev) bool {
	unsafe {
	slot := pci_acquire(voidptr(device)) or { return false }
	defer { pci_put(slot) }
	value, status := pci_raw_read(slot, 0, 4)
	return status == 0 && value == ((u32(device.device) << 16) | u32(device.vendor))

	}
}
