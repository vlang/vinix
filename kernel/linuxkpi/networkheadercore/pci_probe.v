// SPDX-License-Identifier: GPL-2.0-only
@[translated]
module networkheadercore
#include "linuxkpi_pci_v_contract.h"

fn pci_initialize_records(slot &PciBinding, driver &C.pci_driver, bdf u32,
	identity u32, class_revision u32, subsystem u32) {
	unsafe {
	
		C.mutex_init(&slot.irq_mutex)
		slot.name = [u8(48), 48, 48, 48, 58, 48, 48, 58, 48, 48, 46, 48, 0]!
		digits := c'0123456789abcdef'
		slot.name[5] = digits[(bdf >> 12) & 15]
		slot.name[6] = digits[(bdf >> 8) & 15]
		slot.name[8] = digits[(bdf >> 7) & 1]
		slot.name[9] = digits[(bdf >> 3) & 15]
		slot.name[11] = digits[bdf & 7]
		device_initialize(&slot.bus.dev)
		slot.bus.dev.init_name = &C.vnp_const_char(c'pci0000:00')
		slot.bus.dev.release = pci_bus_release
		C.INIT_LIST_HEAD(&slot.bus.node)
		C.INIT_LIST_HEAD(&slot.bus.children)
		C.INIT_LIST_HEAD(&slot.bus.devices)
		C.INIT_LIST_HEAD(&slot.bus.slots)
		C.INIT_LIST_HEAD(&slot.bus.resources)
		slot.bus.number = u8(bdf >> 8)
		slot.bus.primary = u8(bdf >> 8)
		C.memcpy(&slot.bus.name[0], c'0000:00', 8)
		device_initialize(&slot.device.dev)
		slot.device.dev.init_name = &C.vnp_const_char(&slot.name[0])
		slot.device.dev.release = pci_device_release
		slot.device.dev.parent = get_device(&slot.bus.dev)
		slot.device.dev.bus = &pci_facade_bus_type
		slot.device.dev.driver = &driver.driver
		slot.device.bus = &slot.bus
		slot.device.devfn = bdf & 0xff
		slot.device.vendor = u16(identity)
		slot.device.device = u16(identity >> 16)
		slot.device.subsystem_vendor = u16(subsystem)
		slot.device.subsystem_device = u16(subsystem >> 16)
		slot.device.class = class_revision >> 8
		slot.device.revision = u8(class_revision)
		slot.device.driver = driver
		slot.device.cfg_size = 256
		slot.device.dev.dma_mask = &slot.device.dma_mask
		slot.device.dev.dma_parms = &slot.device.dma_parms
		mask := u64(0xffffffff)
		pci_store_u64(&slot.device.dma_mask, mask)
		pci_store_u64(&slot.device.dev.coherent_dma_mask, mask)
		pci_store_u64(&slot.device.dma_parms.segment_boundary_mask, mask)
		slot.device.dma_parms.max_segment_size = 65536
		power := i32(0)
		channel := u32(1)
		pci_store_u32(&slot.device.current_state, u32(power))
		pci_store_u32(&slot.device.error_state, u32(channel))
		C.atomic_set(&slot.device.enable_cnt, 0)
		C.spin_lock_init(&slot.device.pcie_cap_lock)
		C.INIT_LIST_HEAD(&slot.device.bus_list)
		C.list_add_tail(&slot.device.bus_list, &slot.bus.devices)
	

	}
}

fn pci_dma_associated(device &C.device) bool {
	unsafe {
	flags := dma_enter()
	defer { dma_leave(flags) }
	for i in 0 .. 8 {
		if network_dma_devices[i].phase != .free
			&& network_dma_devices[i].device == voidptr(device) { return true }
	}
	return false

	}
}

// Failure diagnostics use the genuine printk entry and fixed strings only.
// The caller retains all ownership and receives the original status unchanged.
// Native-info failure has no trusted BDF, so identify that attempt by its token.
fn pci_probe_failure(bdf u32, token u64, stage &char, status i32) i32 {
	if bdf == ~u32(0) {
		C._printk(c'\x01\x33linuxkpi: e1000e probe token=%08x%08x stage=%s status=%d\n',
			u32(token >> 32), u32(token), stage, status)
	} else {
		C._printk(c'\x01\x33linuxkpi: e1000e probe 0000:%02x:%02x.%u stage=%s status=%d\n',
			bdf >> 8, (bdf >> 3) & 31, bdf & 7, stage, status)
	}
	return status
}

fn pci_foreign_probe(context voidptr, native_owner voidptr, token u64, retained &voidptr) i32 {
	unsafe {
	if retained ==  nil  { return pci_probe_failure(~u32(0), token, c'retained-output', -22) }
	driver :=  &C.pci_driver(context) 
	info :=  &u32(C.vinix_stack_alloc(16)) 
	mut result := C.vinix_linuxkpi_pci_native_info(token, info,
		 info + 1 ,  info + 2 ,  info + 3 )
	if result != 0 { return pci_probe_failure(~u32(0), token, c'native-info', result) }
	bdf :=  info[0] 
	identity :=  info[1] 
	class_revision :=  info[2] 
	subsystem :=  info[3] 
	id := pci_match_id(driver, identity, subsystem, class_revision)
	if id ==  nil  { return pci_probe_failure(bdf, token, c'id-match', -19) }
	flags := pci_enter()
	mut slot := &PciBinding( nil )
	for i in 0 .. 8 {
		if pci_facade_bindings[i].phase == .free {
			slot =  &pci_facade_bindings[i] 
			
				C.memset(slot, 0, sizeof(PciBinding))
				slot.native_owner = native_owner
				slot.token = token
				slot.phase = .preparing
			
			break
		}
	}
	pci_leave(flags)
	if slot ==  nil  { return pci_probe_failure(bdf, token, c'binding-slot', -28) }
	pci_initialize_records(slot, driver, bdf, identity, class_revision, subsystem)
	// Native checked removal owns every partial record from this point.
	 *retained = voidptr(slot) 
	result = pci_discover_config(slot)
	if result != 0 { return result }
	result = dma_attach( &slot.device.dev , native_owner, token)
	slot.dma_owned = pci_dma_associated( &slot.device.dev )
	if result != 0 { return pci_probe_failure(bdf, token, c'dma-attach', result) }
	result = driver.probe( &slot.device , id)
	slot.netdev = slot.device.dev.driver_data
	if result != 0 { return pci_probe_failure(bdf, token, c'driver-probe', result) }
	slot.original_probed = true
	if slot.error != 0 { return pci_probe_failure(bdf, token, c'driver-error', slot.error) }
	if slot.netdev ==  nil  { return pci_probe_failure(bdf, token, c'netdev-missing', -19) }
	result = C.vinix_linuxkpi_network_device_activate(slot.netdev, voidptr(slot), voidptr(pci_network_fence))
	if result != 0 {
		pci_irq_report_failure(slot)
		return pci_probe_failure(bdf, token, c'network-activate', result)
	}
	slot.opened = true
	flags2 := pci_enter()
	result = slot.error
	if result == 0 { slot.phase = .active }
	pci_leave(flags2)
	if result != 0 { return pci_probe_failure(bdf, token, c'activation-error', result) }
	return result

	}
}

// Fault path: revoke admission without waiting or destroying storage.
fn pci_network_fence(context voidptr) {
	unsafe {
		mut slot := &PciBinding(context)
		flags := pci_enter()
		if slot.phase in [.free, .retired] { pci_leave(flags); return }
		// Publication precedes hardware fencing; later admission can never
		// re-enable this owner until checked removal and a fresh probe.
		slot.phase = .closing
		if slot.error == 0 { slot.error = -5 }
		mut status := i32(0)
		if slot.irq_registered { status = C.vinix_linuxkpi_pci_msi_disable(slot.msi_handle) }
		command := C.vinix_linuxkpi_pci_native_command(slot.token, 4, 0x400)
		if status == 0 { status = command }
		pci_leave(flags)
		if status != 0 { pci_record_error(slot, status); pci_poison_dma(slot) }
	}
}

