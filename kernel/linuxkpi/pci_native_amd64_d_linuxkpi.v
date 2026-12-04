// SPDX-License-Identifier: GPL-2.0-only
// Native ownership/transport; original Linux layouts stay in header-compiled V.
@[has_globals]
module linuxkpi

import devcore
import klock
import lib

#include "pci_config.h"
#include "linuxkpi_pci_native.h"
#include "stack_slots.h"

type PciForeignMatch = fn (voidptr, u32, u32, u32) bool
type PciForeignProbe = fn (voidptr, voidptr, u64, &voidptr) i32
type PciForeignRemove = fn (voidptr, voidptr) i32

struct PciNativeBinding {
mut:
	owner &devcore.Device = unsafe { nil }
	generation u64
	bdf u32
	identity u32
	class_revision u32
	subsystem u32
	foreign voidptr
	users u32
	retiring bool
}
__global (
	pci_native_lock klock.Lock
	pci_native_bindings [8]PciNativeBinding
	pci_native_generation u64
	pci_native_driver &devcore.Driver = unsafe { nil }
	pci_foreign_context voidptr
	pci_foreign_match PciForeignMatch = unsafe { nil }
	pci_foreign_probe PciForeignProbe = unsafe { nil }
	pci_foreign_remove PciForeignRemove = unsafe { nil }
	pci_foreign_active bool
)
fn pci_native_root_function(dev &devcore.Device) bool {
	return dev.bus == .pci && dev.pci != unsafe { nil } && dev.pci.bus == 0
		&& dev.pci.parent < 0 && (dev.pci.header_type & 0x7f) == 0
}
fn pci_native_observe(dev &devcore.Device) (u32, u32, u32, u32, i32) {
	if !pci_native_root_function(dev) || dev.has_been_removed() {
		return u32(0), u32(0), u32(0), u32(0), i32(-95)
	}
	bdf := (u32(dev.pci.bus) << 8) | (u32(dev.pci.slot) << 3) | u32(dev.pci.function)
	identity, id_status := pci_irq_raw_read(bdf, 0, 4)
	if id_status != 0 || identity != ((u32(dev.device) << 16) | u32(dev.vendor))
		|| u16(identity) == 0xffff {
		return bdf, u32(0), u32(0), u32(0), i32(-19)
	}
	class_revision, class_status := pci_irq_raw_read(bdf, 8, 4)
	subsystem, subsystem_status := pci_irq_raw_read(bdf, 0x2c, 4)
	if class_status != 0 || subsystem_status != 0 {
		return bdf, u32(0), u32(0), u32(0), i32(-5)
	}
	return bdf, identity, class_revision, subsystem, i32(0)
}
// These callbacks run under devcore's recursive binding gate.
fn pci_native_matches(dev &devcore.Device) bool {
	if !pci_foreign_active || pci_foreign_match == unsafe { nil } { return false }
	_, identity, class_revision, subsystem, status := pci_native_observe(dev)
	matched := status == 0 && pci_foreign_match(pci_foreign_context, identity, subsystem, class_revision)
	if dev.class == 2 && dev.subclass == 0 && dev.pci != unsafe { nil } {
		C.kprintf(c'linuxkpi: Ethernet PCI %04x:%04x at 0000:%02x:%02x.%u match=%u status=%d\n',
			u32(dev.vendor), u32(dev.device), u32(dev.pci.bus), u32(dev.pci.slot),
			u32(dev.pci.function), if matched { u32(1) } else { u32(0) }, status)
	}
	return matched
}

fn pci_native_probe(mut dev devcore.Device) bool {
	if !pci_foreign_active || dev.driver_data != unsafe { nil } { return false }
	bdf, identity, class_revision, subsystem, status := pci_native_observe(dev)
	if status != 0 { return false }
	pci_native_lock.acquire()
	if pci_native_generation == (~u64(0) >> 8) {
		pci_native_lock.release()
		return false
	}
	mut index := -1
	for i in 0 .. 8 {
		if pci_native_bindings[i].owner == unsafe { nil } { index = i; break }
	}
	if index < 0 { pci_native_lock.release(); return false }
	pci_native_generation++
	mut binding := unsafe { &pci_native_bindings[index] }
	unsafe {
		*binding = PciNativeBinding{
			owner: dev
			generation: pci_native_generation
			bdf: bdf
			identity: identity
			class_revision: class_revision
			subsystem: subsystem
		}
	}
	handle := (binding.generation << 8) | u64(index + 1)
	dev.driver_data = voidptr(binding)
	pci_native_lock.release()
	// Publish a retained original record before fallible owned setup.
	result := pci_foreign_probe(pci_foreign_context, voidptr(dev), handle, &binding.foreign)
	if result == 0 {
		C.kprintf(c'linuxkpi: unchanged e1000e bound %04x:%04x at 0000:%02x:%02x.%u\n',
			u32(dev.vendor), u32(dev.device), bdf >> 8, (bdf >> 3) & 31, bdf & 7)
	} else {
		C.kprintf(c'linuxkpi: unchanged e1000e probe failed %04x:%04x at 0000:%02x:%02x.%u status=%d\n',
			u32(dev.vendor), u32(dev.device), bdf >> 8, (bdf >> 3) & 31, bdf & 7, result)
	}
	return result == 0
}
fn pci_native_remove(mut dev devcore.Device) bool {
	if dev.driver_data == unsafe { nil } { return true }
	mut binding := unsafe { &PciNativeBinding(dev.driver_data) }
	pci_native_lock.acquire()
	if voidptr(binding.owner) != voidptr(dev) || binding.users != 0 {
		pci_native_lock.release()
		return false
	}
	foreign := binding.foreign
	pci_native_lock.release()
	if foreign != unsafe { nil } {
		if pci_foreign_remove == unsafe { nil } { return false }
		result := pci_foreign_remove(pci_foreign_context, foreign)
		if result != 0 {
			C.kprintf(c'linuxkpi: e1000e removal retained 0000:%02x:%02x.%u status=%d\n',
				binding.bdf >> 8, (binding.bdf >> 3) & 31, binding.bdf & 7, result)
			return false
		}
	}
	pci_native_lock.acquire()
	// Foreign cleanup has closed admission. Never call its completed
	// destructor a second time while a native transport pin retires.
	binding.foreign = unsafe { nil }
	binding.retiring = true
	if binding.users != 0 { pci_native_lock.release(); return false }
	unsafe { *binding = PciNativeBinding{} }
	dev.driver_data = unsafe { nil }
	pci_native_lock.release()
	return true
}

// Native system sleep fails until original PM and platform power transitions exist.
fn pci_native_suspend(mut dev devcore.Device) bool {
	return false
}
fn pci_native_shutdown(mut dev devcore.Device) {
	// Checked teardown fences MSI and bus mastering before releasing storage.
	if !pci_native_remove(mut dev) {
		lib.kpanic(unsafe { nil }, c'linuxkpi: PCI shutdown could not quiesce device')
	}
}

// This profile admits one built-in Linux PCI driver; its native registration
// record is permanent. Original records are retained on every failed cleanup.
@[export: 'vinix_linuxkpi_pci_native_register']
fn pci_native_register(context voidptr, matches voidptr, probe voidptr, remove voidptr) i32 {
	if !smp_boot_context() { return -35 }
	if context == unsafe { nil } || matches == unsafe { nil } || probe == unsafe { nil }
		|| remove == unsafe { nil } { return -22 }
	devcore.freeze_bindings()
	defer { devcore.thaw_bindings() }
	if pci_foreign_active || (pci_foreign_context != unsafe { nil } && pci_foreign_context != context) {
		return -16
	}
	if pci_native_driver != unsafe { nil } && pci_native_driver.bound != 0 { return -16 }
	pci_native_lock.acquire()
	mut retained := false
	for i in 0 .. 8 {
		if pci_native_bindings[i].owner != unsafe { nil } { retained = true }
	}
	pci_native_lock.release()
	if retained { return -16 }
	pci_foreign_context = context
	pci_foreign_match = unsafe { PciForeignMatch(matches) }
	pci_foreign_probe = unsafe { PciForeignProbe(probe) }
	pci_foreign_remove = unsafe { PciForeignRemove(remove) }
	pci_foreign_active = true
	if pci_native_driver == unsafe { nil } {
		registered := devcore.register_driver(devcore.Driver{
			name: 'e1000e-linux'
			bus: .pci
			matches: pci_native_matches
			probe: pci_native_probe
			remove_checked: pci_native_remove
			suspend: pci_native_suspend
			shutdown: pci_native_shutdown
			shutdown_complete: pci_native_shutdown_complete
		}) or {
			pci_foreign_active = false
			pci_foreign_context = unsafe { nil }
			return -28
		}
		pci_native_driver = registered
	} else {
		for i in 0 .. devcore.device_count() {
			mut dev := devcore.device_at(i)
			if dev != unsafe { nil } && dev.driver == unsafe { nil }
				&& dev.state != .removed && pci_native_matches(dev) {
				devcore.bind(mut dev, pci_native_driver.name)
			}
		}
	}
	return 0
}

@[export: 'vinix_linuxkpi_pci_native_unregister']
fn pci_native_unregister(context voidptr) i32 {
	if !smp_boot_context() { return -35 }
	devcore.freeze_bindings()
	defer { devcore.thaw_bindings() }
	if context == unsafe { nil } || context != pci_foreign_context
		|| pci_native_driver == unsafe { nil } { return -19 }
	pci_foreign_active = false
	mut retained := false
	for i in 0 .. devcore.device_count() {
		mut dev := devcore.device_at(i)
		if dev != unsafe { nil } && voidptr(dev.driver) == voidptr(pci_native_driver) {
			if !devcore.unbind(mut dev) { retained = true }
		}
	}
	// Removed records are off the table but still pin the original callback.
	pci_native_lock.acquire()
	for i in 0 .. 8 {
		if pci_native_bindings[i].owner != unsafe { nil } { retained = true }
	}
	pci_native_lock.release()
	return if retained { i32(-16) } else { i32(0) }
}
fn pci_native_acquire(handle u64) ?&PciNativeBinding {
	index := u8(handle)
	generation := handle >> 8
	if index == 0 || index > 8 || generation == 0 { return none }
	pci_native_lock.acquire()
	defer { pci_native_lock.release() }
	mut binding := unsafe { &pci_native_bindings[index - 1] }
	if binding.owner == unsafe { nil } || binding.retiring || binding.generation != generation
		|| binding.users == ~u32(0) || binding.owner.has_been_removed() { return none }
	binding.users++
	return binding
}
fn pci_native_put(mut binding PciNativeBinding) {
	pci_native_lock.acquire()
	binding.users--
	pci_native_lock.release()
}
fn pci_native_present(binding &PciNativeBinding) bool {
	value, status := pci_irq_raw_read(binding.bdf, 0, 4)
	return status == 0 && value == binding.identity && !binding.owner.has_been_removed()
}
@[export: 'vinix_linuxkpi_pci_native_info']
fn pci_native_info(handle u64, bdf &u32, identity &u32, class_revision &u32, subsystem &u32) i32 {
	if bdf == unsafe { nil } || identity == unsafe { nil } || class_revision == unsafe { nil }
		|| subsystem == unsafe { nil } { return -22 }
	mut binding := pci_native_acquire(handle) or { return -19 }
	defer { pci_native_put(mut binding) }
	if !pci_native_present(binding) { return -19 }
	unsafe {
		*bdf = binding.bdf
		*identity = binding.identity
		*class_revision = binding.class_revision
		*subsystem = binding.subsystem
	}
	return 0
}
@[export: 'vinix_linuxkpi_pci_native_read']
fn pci_native_read(handle u64, offset u32, width u32, value &u32) i32 {
	if value == unsafe { nil } || (width != 1 && width != 2 && width != 4)
		|| offset > 256 - width || offset & (width - 1) != 0 { return -22 }
	mut binding := pci_native_acquire(handle) or { return -19 }
	defer { pci_native_put(mut binding) }
	if !pci_native_present(binding) { return -19 }
	result := unsafe { &u32(C.vinix_stack_alloc(4)) }
	unsafe { *result = 0 }
	status := C.vinix_pci_config_read(0, binding.bdf >> 8, (binding.bdf >> 3) & 31,
		binding.bdf & 7, u64(offset), width, result)
	if status != 0 { return pci_irq_transport_status(status) }
	if !pci_native_present(binding) { return -19 }
	unsafe { *value = *result }
	return 0
}
@[export: 'vinix_linuxkpi_pci_native_write']
fn pci_native_write(handle u64, offset u32, width u32, value u32) i32 {
	if (width != 1 && width != 2 && width != 4)
		|| offset > 256 - width || offset & (width - 1) != 0 { return -22 }
	mut binding := pci_native_acquire(handle) or { return -19 }
	defer { pci_native_put(mut binding) }
	if !pci_native_present(binding) { return -19 }
	status := C.vinix_pci_config_write(0, binding.bdf >> 8, (binding.bdf >> 3) & 31,
		binding.bdf & 7, u64(offset), width, value)
	if status != 0 { return pci_irq_transport_status(status) }
	return if pci_native_present(binding) { i32(0) } else { i32(-19) }
}
@[export: 'vinix_linuxkpi_pci_native_command']
fn pci_native_command(handle u64, clear u16, set u16) i32 {
	mut binding := pci_native_acquire(handle) or { return -19 }
	defer { pci_native_put(mut binding) }
	if !pci_native_present(binding) { return -19 }
	status := C.vinix_pci_config_update_command(0, binding.bdf >> 8,
		(binding.bdf >> 3) & 31, binding.bdf & 7, clear, set)
	if status != 0 { return pci_irq_transport_status(status) }
	command, read_status := pci_irq_raw_read(binding.bdf, 4, 2)
	if read_status != 0 || !pci_native_present(binding) { return -19 }
	if (u16(command) & set) != set || (u16(command) & (clear & ~set)) != 0 { return -5 }
	return 0
}

@[noreturn]
@[export: 'vinix_linuxkpi_pci_native_fatal']
fn pci_native_fatal() {
	lib.kpanic(unsafe { nil }, c'linuxkpi: ownership could not quiesce; unsafe driver unwind stopped')
}

@[export: 'vinix_linuxkpi_pci_native_may_wait']
fn pci_native_may_wait() bool { return smp_boot_context() }

fn pci_native_shutdown_complete() bool {
	pci_native_lock.acquire()
	defer { pci_native_lock.release() }
	for i in 0 .. 8 {
		if pci_native_bindings[i].owner != unsafe { nil } { return false }
	}
	return true
}
