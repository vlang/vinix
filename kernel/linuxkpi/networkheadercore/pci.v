// SPDX-License-Identifier: GPL-2.0-only
// Bounded ownership ledger around original Linux PCI/device records.
@[has_globals]
@[translated]
module networkheadercore
#include "linuxkpi_pci_v_contract.h"

type PciLinuxIrq = fn (i32, voidptr) C.vnp_irq_return
enum PciPhase { free preparing active closing retired }
struct PciIrqRecord {
mut:
	handle u64
	irq u32
	handler PciLinuxIrq = unsafe { nil }
	argument voidptr
	name &C.vnp_const_char = unsafe { nil }
	registered bool
	registration u32
	entries u32
	invoked u32
	reject_flags u32
	reject_phase u32
	reject_error i32
}
struct PciIrqReference {
	owner &PciBinding = unsafe { nil }
	index int
}
struct PciBinding {
mut:
	device C.pci_dev
	bus C.pci_bus
	name [13]u8
	native_owner voidptr
	token u64
	phase PciPhase
	users u32
	error i32
	original_probed bool
	original_removed bool
	opened bool
	stopped bool
	dma_owned bool
	refs_dropped bool
	device_released bool
	bus_released bool
	netdev voidptr
	claims u32
	enabled u32
	initial_command u16
	config_touched bool
	config_poisoned bool
	interrupts [3]PciIrqRecord
	msix_group u64
	msix_table voidptr
	irq_busy bool
	irq_mutex C.mutex
	irq_quarantined bool
	saved [16]u32
	saved_pcie [7]u16
	saved_pcie_valid u32
}

__global (
	pci_facade_guard C.spinlock_t
	pci_facade_bindings [8]PciBinding
	pci_facade_driver &C.pci_driver = unsafe { nil }
)

// Use the compiler-supported original-symbol export for this real record.
@[export: 'pci_bus_type']
__global pci_facade_bus_type C.bus_type

fn C.vinix_linuxkpi_pci_native_register(voidptr, voidptr, voidptr, voidptr) i32
fn C.vinix_linuxkpi_pci_native_unregister(voidptr) i32
fn C.vinix_linuxkpi_pci_native_info(u64, &u32, &u32, &u32, &u32) i32
fn C.vinix_linuxkpi_pci_native_read(u64, u32, u32, &u32) i32
fn C.vinix_linuxkpi_pci_native_write(u64, u32, u32, u32) i32
fn C.vinix_linuxkpi_pci_native_command(u64, u16, u16) i32
@[noreturn]
fn C.vinix_linuxkpi_pci_native_fatal()
fn C.vinix_linuxkpi_network_device_activate(voidptr, voidptr, voidptr) i32
fn C.vinix_linuxkpi_network_device_quiesce(voidptr) bool
fn C.vinix_linuxkpi_network_device_drained(voidptr) bool
fn C.vinix_linuxkpi_network_device_released(voidptr) bool
fn C.vinix_linuxkpi_pci_native_may_wait() bool
fn C.list_add_tail(&C.list_head, &C.list_head)
fn C.list_del_init(&C.list_head)

fn pci_enter() uint {
	unsafe { return C.vkp_spin_lock_irqsave( &pci_facade_guard ) 
	}
}
fn pci_leave(flags uint) {
	unsafe { C.vkp_spin_unlock_irqrestore( &pci_facade_guard , flags) 
	}
}

fn pci_lookup_locked(device voidptr) &PciBinding {
	unsafe {
	for i in 0 .. 8 {
		if pci_facade_bindings[i].phase != .free
			&& voidptr( &pci_facade_bindings[i].device ) == device {
			return  &pci_facade_bindings[i] 
		}
	}
	return  nil 

	}
}
fn pci_acquire(device voidptr) ?&PciBinding {
	unsafe {
	flags := pci_enter()
	defer { pci_leave(flags) }
	mut slot := pci_lookup_locked(device)
	if slot ==  nil  || slot.phase in [.free, .retired] || slot.users == ~u32(0) {
		return none
	}
	slot.users++
	return slot

	}
}
fn pci_put(slot &PciBinding) {
	unsafe {
	flags := pci_enter()
	 slot.users-- 
	pci_leave(flags)

	}
}
fn pci_record_error(slot &PciBinding, status i32) {
	unsafe {
	if status == 0 { return }
	flags := pci_enter()
	 if slot.error == 0 { slot.error = status } 
	pci_leave(flags)

	}
}
fn pci_ulong(value C.vnp_ulong) u64 {
	unsafe {
	source :=  &C.vnp_ulong(C.vinix_stack_alloc(8)) 
	result :=  &u64(C.vinix_stack_alloc(8)) 
	 *source = value; C.memcpy(result, source, 8); return *result 

	}
}
fn pci_resource_value(value C.vnp_resource_size) u64 {
	unsafe {
	source :=  &C.vnp_resource_size(C.vinix_stack_alloc(8)) 
	result :=  &u64(C.vinix_stack_alloc(8)) 
	 *source = value; C.memcpy(result, source, 8); return *result 

	}
}
fn pci_store_u64(destination voidptr, value u64) {
	unsafe {
	source :=  &u64(C.vinix_stack_alloc(8)) 
	 *source = value; C.memcpy(destination, source, 8) 

	}
}
fn pci_store_u32(destination voidptr, value u32) {
	unsafe {
	source :=  &u32(C.vinix_stack_alloc(4)) 
	 *source = value; C.memcpy(destination, source, 4) 

	}
}

fn pci_reap_locked(slot &PciBinding) {
	unsafe {
	if slot.phase == .retired && slot.device_released && slot.bus_released && slot.users == 0
		&& !pci_irq_owned_locked(slot) && slot.msix_group == 0 && slot.msix_table == nil {
		 C.memset(slot, 0, sizeof(PciBinding)) 
	}

	}
}
fn pci_device_release(device &C.device) {
	unsafe {
	flags := pci_enter()
	mut parent := &C.device( nil )
	for i in 0 .. 8 {
		mut slot :=  &pci_facade_bindings[i] 
		if slot.phase != .free && voidptr(&slot.device.dev) == voidptr(device) {
			parent = slot.device.dev.parent
			 slot.device.dev.parent = nil 
			slot.device_released = true
			pci_reap_locked(slot)
			break
		}
	}
	pci_leave(flags)
	put_device(parent)

	}
}
fn pci_bus_release(device &C.device) {
	unsafe {
	flags := pci_enter()
	for i in 0 .. 8 {
		mut slot :=  &pci_facade_bindings[i] 
		if slot.phase != .free && voidptr(&slot.bus.dev) == voidptr(device) {
			slot.bus_released = true
			pci_reap_locked(slot)
			break
		}
	}
	pci_leave(flags)

	}
}

fn pci_match_id(driver &C.pci_driver, identity u32, subsystem u32, class_revision u32) &C.vnp_const_pci_id {
	unsafe {
	if driver ==  nil  || driver.id_table ==  nil  { return  nil  }
	// Linux 6.6.157 hw.h: 82574L (QEMU), TGP I219-LM13 and I219-V13.
	// Keep unreviewed silicon variants out of this initial ownership profile.
	if u16(identity) != 0x8086 || u16(identity >> 16) !in [u16(0x10d3), 0x15fb, 0x15fc] {
		return  nil 
	}
	// The built-in driver's static table is trusted code, bounded for malformed tables.
	for i in 0 .. 4096 {
		id :=  &C.pci_device_id(driver.id_table) + i 
		if id.vendor == 0 && id.device == 0 && id.subvendor == 0 && id.subdevice == 0
			&& id.class_mask == 0 { break }
		if id.override_only != 0 { continue }
		if (id.vendor == 0xffffffff || id.vendor == u32(u16(identity)))
			&& (id.device == 0xffffffff || id.device == identity >> 16)
			&& (id.subvendor == 0xffffffff || id.subvendor == u32(u16(subsystem)))
			&& (id.subdevice == 0xffffffff || id.subdevice == subsystem >> 16)
			&& ((id.class ^ (class_revision >> 8)) & id.class_mask) == 0 {
			return  &C.vnp_const_pci_id(id) 
		}
	}
	return  nil 

	}
}
fn pci_foreign_match(context voidptr, identity u32, subsystem u32, class_revision u32) bool {
	unsafe {
	return pci_match_id( &C.pci_driver(context) , identity, subsystem, class_revision) !=  nil 

	}
}


