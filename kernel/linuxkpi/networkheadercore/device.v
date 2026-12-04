// SPDX-License-Identifier: GPL-2.0-only
// Original device/kref storage; native devcore owns enumeration and binding.
@[translated]
module networkheadercore
#include "linuxkpi_pci_v_contract.h"

fn C.INIT_LIST_HEAD(&C.list_head)
fn C.kref_init(&C.kref)
fn C.kref_get_unless_zero(&C.kref) bool
fn C.refcount_dec_and_test(&C.refcount_t) bool
fn C.mutex_init(&C.mutex)
fn C.spin_lock_init(&C.spinlock_t)
fn C.atomic_set(&C.atomic_t, i32)
fn C.atomic_read(&C.atomic_t) i32

@[export: 'device_initialize']
pub fn device_initialize(device &C.device) {
	if device == unsafe { nil } { return }
	unsafe {
		C.kref_init(&device.kobj.kref)
		C.INIT_LIST_HEAD(&device.kobj.entry)
		device.kobj.state_initialized = 1
		C.INIT_LIST_HEAD(&device.dma_pools)
		C.mutex_init(&device.mutex)
		C.spin_lock_init(&device.driver_override.@lock)
		C.spin_lock_init(&device.devres_lock)
		C.INIT_LIST_HEAD(&device.devres_head)
		C.INIT_LIST_HEAD(&device.links.suppliers)
		C.INIT_LIST_HEAD(&device.links.consumers)
		C.INIT_LIST_HEAD(&device.links.defer_sync)
		mut no_driver := u32(0)
		C.memcpy(&device.links.status, &no_driver, 4)
	}
}

@[export: 'get_device']
pub fn get_device(device &C.device) &C.device {
	if device != unsafe { nil } && C.kref_get_unless_zero(unsafe { &device.kobj.kref }) {
		return device
	}
	return unsafe { nil }
}

@[export: 'put_device']
pub fn put_device(device &C.device) {
	if device == unsafe { nil } { return }
	if C.refcount_dec_and_test(unsafe { &device.kobj.kref.refcount }) {
		if device.release != unsafe { nil } {
			device.release(device)
		} else {
			// Retain a record without a declared destructor; never infer its owner.
			C.WARN_ON_ONCE(true)
		}
	}
}
