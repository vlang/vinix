// SPDX-License-Identifier: GPL-2.0-only
@[translated]
module networkheadercore
#include "linuxkpi_pci_v_contract.h"

fn pci_raw_read(slot &PciBinding, offset u32, width u32) (u32, i32) {
	unsafe {
	value :=  &u32(C.vinix_stack_alloc(4)) 
	 *value = 0 
	status := C.vinix_linuxkpi_pci_native_read(slot.token, offset, width, value)
	return  *value , status

	}
}
fn pci_write_checked(slot &PciBinding, offset u32, width u32, value u32) i32 {
	unsafe {
	status := C.vinix_linuxkpi_pci_native_write(slot.token, offset, width, value)
	if status != 0 { return status }
	observed, read_status := pci_raw_read(slot, offset, width)
	if read_status != 0 { return read_status }
	mask := if width == 1 { u32(0xff) } else if width == 2 { u32(0xffff) } else { ~u32(0) }
	return if observed == (value & mask) { i32(0) } else { i32(-5) }

	}
}

// Discover only conventional capabilities. The native transport does not
// pretend an unavailable extended configuration aperture exists.
fn pci_discover_capabilities(slot &PciBinding) i32 {
	unsafe {
	status_word, status := pci_raw_read(slot, 6, 2)
	if status != 0 { return status }
	if status_word & 0x10 == 0 { return 0 }
	first, first_status := pci_raw_read(slot, 0x34, 1)
	if first_status != 0 { return first_status }
	mut position := first
	mut visited := [64]bool{}
	for position != 0 {
		if position < 0x40 || position > 0xfc || position & 3 != 0 || visited[position >> 2] {
			return -22
		}
		visited[position >> 2] = true
		header, read_status := pci_raw_read(slot, position, 2)
		if read_status != 0 { return read_status }
		match u8(header) {
			1 {
				if position > 0xf8 { return -22 }
				control, rc := pci_raw_read(slot, position + 4, 2)
				if rc != 0 { return rc }
				state := u32(control & 3)
				
					slot.device.pm_cap = u8(position)
					pci_store_u32(&slot.device.current_state, u32(state))
				
			}
			5 {
				control, rc := pci_raw_read(slot, position + 2, 2)
				if rc != 0 { return rc }
				if control & 1 != 0 { return -16 }
				if slot.device.msi_cap != 0 { return -22 }
				 slot.device.msi_cap = u8(position) 
			}
			0x10 {
				flags, rc := pci_raw_read(slot, position + 2, 2)
				if rc != 0 || position > 0xf4 { return if rc != 0 { rc } else { i32(-22) } }
				capability, cap_rc := pci_raw_read(slot, position + 4, 4)
				if cap_rc != 0 { return cap_rc }
				if slot.device.pcie_cap != 0 { return -22 }
				
					slot.device.pcie_cap = u8(position)
					slot.device.pcie_flags_reg = u16(flags)
					slot.device.devcap = capability
				
			}
			0x11 {
				control, rc := pci_raw_read(slot, position + 2, 2)
				if rc != 0 { return rc }
				if control & 0x8000 != 0 { return -16 }
				if slot.device.msix_cap != 0 { return -22 }
				 slot.device.msix_cap = u8(position) 
			}
			else {}
		}
		position = (header >> 8) & 0xff
	}
	return 0

	}
}

fn pci_restore_bars(slot &PciBinding, original [6]u32) i32 {
	unsafe {
	mut failure := i32(0)
	// Decoding and bus mastering remain off until every original value verifies.
	for i := 5; i >= 0; i-- {
		status := pci_write_checked(slot, u32(0x10 + i * 4), 4, original[i])
		if failure == 0 && status != 0 { failure = status }
	}
	if failure != 0 { pci_record_error(slot, failure) }
	return failure

	}
}

fn pci_size_bars(slot &PciBinding) i32 {
	unsafe {
	mut original := [6]u32{}
	for i in 0 .. 6 {
		value, status := pci_raw_read(slot, u32(0x10 + i * 4), 4)
		if status != 0 { return status }
		original[i] = value
	}
	command, command_status := pci_raw_read(slot, 4, 2)
	if command_status != 0 { return command_status }
	 slot.initial_command = u16(command); slot.config_touched = true 
	mut failure := C.vinix_linuxkpi_pci_native_command(slot.token, 7, 0x400)
	if failure != 0 {  slot.config_poisoned = true ; return failure }
	mut index := 0
	for index < 6 {
		offset := u32(0x10 + index * 4)
		low := original[index]
		io := low & 1 != 0
		wide := !io && (low & 6) == 4
		if (!io && (low & 6) != 0 && !wide) || (wide && index == 5) {
			failure = -95
			break
		}
		failure = C.vinix_linuxkpi_pci_native_write(slot.token, offset, 4, ~u32(0))
		if failure != 0 { break }
		if wide {
			failure = C.vinix_linuxkpi_pci_native_write(slot.token, offset + 4, 4, ~u32(0))
			if failure != 0 { break }
		}
		probe_low, read_status := pci_raw_read(slot, offset, 4)
		if read_status != 0 { failure = read_status; break }
		mut probe_high := u32(0)
		if wide {
			value, high_status := pci_raw_read(slot, offset + 4, 4)
			if high_status != 0 { failure = high_status; break }
			probe_high = value
		}
		address_mask := if io { u32(0xfffffffc) } else { u32(0xfffffff0) }
		mut mask := u64(probe_low & address_mask)
		mut base := u64(low & address_mask)
		if wide {
			mask |= u64(probe_high) << 32
			base |= u64(original[index + 1]) << 32
		}
		if mask != 0 {
			if !wide { mask |= u64(0xffffffff) << 32 }
			size := (~mask) + 1
			if size == 0 || size & (size - 1) != 0 || base == 0
				|| base & (size - 1) != 0 || size - 1 > ~u64(0) - base {
				failure = -22
				break
			}
			end := base + size - 1
			mut resource_flags := if io { u64(0x100) } else { u64(0x200) }
			if wide { resource_flags |= 0x100000 }
			if !io && low & 8 != 0 { resource_flags |= 0x2000 }
			
				pci_store_u64(&slot.device.resource[index].start, base)
				pci_store_u64(&slot.device.resource[index].end, end)
				pci_store_u64(&slot.device.resource[index].flags, resource_flags)
				slot.device.resource[index].name = slot.device.dev.init_name
			
		}
		index += if wide { 2 } else { 1 }
	}
	restored := pci_restore_bars(slot, original)
	if restored != 0 {
		 slot.config_poisoned = true 
		return restored
	}
	// Preserve firmware decoding, but never restore unowned bus mastering.
	command_restore := C.vinix_linuxkpi_pci_native_command(slot.token, 7,
		u16(command) & 3 | 0x400)
	if command_restore != 0 {  slot.config_poisoned = true ; return command_restore }
	return failure

	}
}

fn pci_discover_config(slot &PciBinding) i32 {
	unsafe {
	bdf := (u32(slot.bus.number) << 8) | slot.device.devfn
	header, header_status := pci_raw_read(slot, 0x0e, 1)
	if header_status != 0 { return pci_probe_failure(bdf, slot.token, c'config-header-read', header_status) }
	if header & 0x7f != 0 { return pci_probe_failure(bdf, slot.token, c'config-header-type', -95) }
	pin, pin_status := pci_raw_read(slot, 0x3d, 1)
	if pin_status != 0 { return pci_probe_failure(bdf, slot.token, c'config-pin-read', pin_status) }
	 slot.device.hdr_type = u8(header); slot.device.pin = u8(pin) 
	cap_status := pci_discover_capabilities(slot)
	if cap_status != 0 { return pci_probe_failure(bdf, slot.token, c'config-capabilities', cap_status) }
	if slot.device.msi_cap == 0 { return pci_probe_failure(bdf, slot.token, c'config-msi-required', -95) }
	bar_status := pci_size_bars(slot)
	if bar_status != 0 { return pci_probe_failure(bdf, slot.token, c'config-bars', bar_status) }
	return bar_status

	}
}

@[export: 'pci_select_bars']
pub fn pci_select_bars(device &C.pci_dev, wanted C.vnp_ulong) i32 {
	unsafe {
	slot := pci_acquire(voidptr(device)) or { return 0 }
	defer { pci_put(slot) }
	mask := pci_ulong(wanted)
	mut result := i32(0)
	for i in 0 .. 6 {
		if pci_ulong(device.resource[i].flags) & mask != 0 { result |= 1 << i }
	}
	return result

	}
}

fn pci_claim_regions(device &C.pci_dev, bars i32, name &C.vnp_const_char, exclusive bool) i32 {
	unsafe {
	if bars & ~0x3f != 0 || bars < 0 || name ==  nil  { return -22 }
	slot := pci_acquire(voidptr(device)) or { return -19 }
	defer { pci_put(slot) }
	flags := pci_enter()
	defer { pci_leave(flags) }
	if slot.phase != .preparing || slot.claims & u32(bars) != 0 { return -16 }
	for i in 0 .. 6 {
		if bars & (1 << i) == 0 { continue }
		resource_flags := pci_ulong(device.resource[i].flags)
		if resource_flags & 0x300 == 0 || pci_resource_value(device.resource[i].start) == 0 {
			return -19
		}
	}
	// Native devcore owns the entire PCI function exclusively. This ledger
	// adds Linux's per-BAR claims without inventing unassigned resources.
	 slot.claims |= u32(bars) 
	for i in 0 .. 6 {
		if bars & (1 << i) == 0 { continue }
		mut resource_flags := pci_ulong(device.resource[i].flags) | u64(0x80000000)
		if exclusive { resource_flags |= 0x08000000 }
		
			pci_store_u64(&device.resource[i].flags, resource_flags)
			device.resource[i].name = name
		
	}
	return 0

	}
}
@[export: 'pci_request_selected_regions']
pub fn pci_request_selected_regions(device &C.pci_dev, bars i32, name &C.vnp_const_char) i32 {
	unsafe {
	return pci_claim_regions(device, bars, name, false)

	}
}
@[export: 'pci_request_selected_regions_exclusive']
pub fn pci_request_selected_regions_exclusive(device &C.pci_dev, bars i32, name &C.vnp_const_char) i32 {
	unsafe {
	return pci_claim_regions(device, bars, name, true)

	}
}
@[export: 'pci_release_selected_regions']
pub fn pci_release_selected_regions(device &C.pci_dev, bars i32) {
	unsafe {
	slot := pci_acquire(voidptr(device)) or { C.WARN_ON_ONCE(true); return }
	defer { pci_put(slot) }
	if bars < 0 || bars & ~0x3f != 0 { C.WARN_ON_ONCE(true); return }
	flags := pci_enter()
	 slot.claims &= ~u32(bars) 
	for i in 0 .. 6 {
		if bars & (1 << i) == 0 { continue }
		resource_flags := pci_ulong(device.resource[i].flags) & ~u64(0x88000000)
		
			pci_store_u64(&device.resource[i].flags, resource_flags)
			device.resource[i].name = device.dev.init_name
		
	}
	pci_leave(flags)

	}
}
@[export: 'pci_request_region']
pub fn pci_request_region(device &C.pci_dev, bar i32, name &C.vnp_const_char) i32 {
	unsafe {
	if bar < 0 || bar >= 6 { return -22 }
	return pci_claim_regions(device, 1 << bar, name, false)

	}
}
@[export: 'pci_release_region']
pub fn pci_release_region(device &C.pci_dev, bar i32) {
	unsafe {
	if bar < 0 || bar >= 6 { C.WARN_ON_ONCE(true); return }
	pci_release_selected_regions(device, 1 << bar)

	}
}
