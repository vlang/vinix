// SPDX-License-Identifier: GPL-2.0-only
// Capability semantics follow Linux drivers/pci/access.c, including RCiEP
// functions whose absent Link/Slot registers read as zero.
@[translated]
module networkheadercore
#include "linuxkpi_pci_v_contract.h"

fn pcie_register_implemented(device &C.pci_dev, position i32) bool {
	unsafe {
	if device ==  nil  || device.pcie_cap == 0 { return false }
	kind := (device.pcie_flags_reg >> 4) & 15
	version := device.pcie_flags_reg & 15
	link := kind in [u16(0), 1, 4, 5, 6, 7, 8]
	downstream := kind == 4 || kind == 6
	return match position {
		2, 4, 8, 10 { true }
		12, 16, 18 { link }
		20, 24, 26 { downstream && device.pcie_flags_reg & 0x100 != 0 }
		28, 30, 32 { kind == 4 || kind == 10 }
		36, 40 { version > 1 }
		44, 48, 50 { link && version > 1 }
		else { false }
	}

	}
}

@[export: 'pcie_capability_read_word']
pub fn pcie_capability_read_word(device &C.pci_dev, position i32, output &u16) i32 {
	unsafe {
	if output ==  nil  { return 0x87 }
	 *output = 0 
	if position < 0 || position & 1 != 0 { return 0x87 }
	if device ==  nil  { return 0x86 }
	if !pcie_register_implemented(device, position) {
		kind := (device.pcie_flags_reg >> 4) & 15
		if device.pcie_cap != 0 && (kind == 4 || kind == 6) && position == 26 {
			 *output = 0x40 
		}
		return 0
	}
	value :=  &u32(C.vinix_stack_alloc(4)) 
	 *value = 0 
	status := pci_config_read(voidptr(device), i32(device.pcie_cap) + position, 2, value)
	if status == 0 {  *output = u16(*value)  }
	return status

	}
}
@[export: 'pcie_capability_write_word']
pub fn pcie_capability_write_word(device &C.pci_dev, position i32, value u16) i32 {
	unsafe {
	if position < 0 || position & 1 != 0 { return 0x87 }
	if device ==  nil  { return 0x86 }
	if !pcie_register_implemented(device, position) { return 0 }
	return pci_config_write(voidptr(device), i32(device.pcie_cap) + position, 2, u32(value))

	}
}

@[export: 'pcie_capability_read_dword']
pub fn pcie_capability_read_dword(device &C.pci_dev, position i32, output &u32) i32 {
	unsafe {
	if output ==  nil  { return 0x87 }
	 *output = 0 
	if position < 0 || position & 3 != 0 { return 0x87 }
	if device ==  nil  { return 0x86 }
	if !pcie_register_implemented(device, position) {
		kind := (device.pcie_flags_reg >> 4) & 15
		if device.pcie_cap != 0 && (kind == 4 || kind == 6) && position == 26 {
			 *output = 0x40 
		}
		return 0
	}
	value :=  &u32(C.vinix_stack_alloc(4)) 
	 *value = 0 
	status := pci_config_read(voidptr(device), i32(device.pcie_cap) + position, 4, value)
	if status == 0 {  *output = u32(*value)  }
	return status

	}
}
@[export: 'pcie_capability_write_dword']
pub fn pcie_capability_write_dword(device &C.pci_dev, position i32, value u32) i32 {
	unsafe {
	if position < 0 || position & 3 != 0 { return 0x87 }
	if device ==  nil  { return 0x86 }
	if !pcie_register_implemented(device, position) { return 0 }
	return pci_config_write(voidptr(device), i32(device.pcie_cap) + position, 4, u32(value))

	}
}

@[export: 'pcie_capability_clear_and_set_word_unlocked']
pub fn pcie_clear_set_word_unlocked(device &C.pci_dev, position i32, clear u16, set u16) i32 {
	unsafe {
	value :=  &u16(C.vinix_stack_alloc(2)) 
	 *value = 0 
	status := pcie_capability_read_word(device, position, value)
	if status != 0 { return status }
	return pcie_capability_write_word(device, position,  (*value & ~clear) | set )

	}
}
@[export: 'pcie_capability_clear_and_set_word_locked']
pub fn pcie_clear_set_word_locked(device &C.pci_dev, position i32, clear u16, set u16) i32 {
	unsafe {
	if device ==  nil  { return 0x86 }
	flags := C.vkp_spin_lock_irqsave( &device.pcie_cap_lock )
	result := pcie_clear_set_word_unlocked(device, position, clear, set)
	C.vkp_spin_unlock_irqrestore( &device.pcie_cap_lock , flags)
	return result

	}
}
@[export: 'pcie_capability_clear_and_set_dword']
pub fn pcie_clear_set_dword(device &C.pci_dev, position i32, clear u32, set u32) i32 {
	unsafe {
	value :=  &u32(C.vinix_stack_alloc(4)) 
	 *value = 0 
	status := pcie_capability_read_dword(device, position, value)
	if status != 0 { return status }
	return pcie_capability_write_dword(device, position,  (*value & ~clear) | set )

	}
}
