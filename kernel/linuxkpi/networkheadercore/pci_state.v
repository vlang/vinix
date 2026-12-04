// SPDX-License-Identifier: GPL-2.0-only
@[translated]
module networkheadercore
#include "linuxkpi_pci_v_contract.h"

@[export: 'pci_save_state']
pub fn pci_save_state(device &C.pci_dev) i32 {
	unsafe {
	slot := pci_acquire(voidptr(device)) or { return -19 }
	defer { pci_put(slot) }
	mut config := [16]u32{}
	mut express := [7]u16{}
	mut valid := u32(0)
	for i in 0 .. 16 {
		value, status := pci_raw_read(slot, u32(i * 4), 4)
		if status != 0 { return status }
		config[i] = value
	}
	positions := [i32(8), 16, 24, 28, 40, 48, 56]!
	for i in 0 .. 7 {
		if !pcie_register_implemented(device, positions[i]) { continue }
		value :=  &u16(C.vinix_stack_alloc(2)) 
		 *value = 0 
		if pcie_capability_read_word(device, positions[i], value) != 0 { return -5 }
		express[i] =  *value 
		valid |= u32(1) << i
	}
	flags := pci_enter()
	
		slot.saved = config
		slot.saved_pcie = express
		slot.saved_pcie_valid = valid
		device.saved_config_space = config
		device.state_saved = 1
	
	pci_leave(flags)
	return 0

	}
}

fn pci_restore_saved(slot &PciBinding) i32 {
	unsafe {
	flags := pci_enter()
	if slot.phase != .preparing || pci_irq_registered_locked(slot) || !slot.dma_owned || slot.error != 0 {
		pci_leave(flags)
		return -16
	}
	config := slot.saved
	express := slot.saved_pcie
	valid := slot.saved_pcie_valid
	pci_leave(flags)
	if config[12] & 1 != 0 { return -95 }
	status := C.vinix_linuxkpi_pci_native_command(slot.token, 7, 0x400)
	if status != 0 { return status }
	mut bars := [6]u32{}
	for i in 0 .. 6 { bars[i] = config[i + 4] }
	restored := pci_restore_bars(slot, bars)
	if restored != 0 { return restored }
	cacheline := pci_write_checked(slot, 0x0c, 2, config[3] & 0xffff)
	if cacheline != 0 { return cacheline }
	positions := [u32(8), 16, 24, 28, 40, 48, 56]!
	for i in 0 .. 7 {
		if valid & (u32(1) << i) == 0 { continue }
		rc := pci_write_checked(slot, u32(slot.device.pcie_cap) + positions[i], 2, express[i])
		if rc != 0 { return rc }
	}
	publish := pci_enter()
	if slot.phase != .preparing || pci_irq_registered_locked(slot) || slot.error != 0 {
		pci_leave(publish)
		return -16
	}
	// Do not replay the adjacent PCI_STATUS write-one-to-clear register.
	command := C.vinix_linuxkpi_pci_native_command(slot.token, 0xffff,
		u16(config[1]) | 0x400)
	if command == 0 {  slot.device.is_busmaster = if config[1] & 4 != 0 { u32(1) } else { u32(0) }  }
	pci_leave(publish)
	return command

	}
}
@[export: 'pci_restore_state']
pub fn pci_restore_state(device &C.pci_dev) {
	unsafe {
	slot := pci_acquire(voidptr(device)) or { C.WARN_ON_ONCE(true); return }
	defer { pci_put(slot) }
	if device.state_saved == 0 { return }
	status := pci_restore_saved(slot)
	if status != 0 { pci_record_error(slot, status); pci_poison_dma(slot); C.WARN_ON_ONCE(true); return }
	 device.state_saved = 0 

	}
}

