// SPDX-License-Identifier: GPL-2.0-only
// Authentic Linux DMA signatures over native owned-buffer services.
// The PCI owner retains original Linux records until every caller drains.
@[has_globals]
@[translated]
module networkheadercore

#include "linuxkpi_network_dma_v_contract.h"

@[typedef]
struct C.vnd_dma_addr {}
@[typedef]
struct C.vnd_u64 {}
@[typedef]
struct C.vnd_direction {}
@[typedef]
struct C.spinlock_t {}
struct C.page {}

fn C.memcpy(voidptr, voidptr, uint) voidptr
fn C.vinix_stack_alloc(uint) voidptr
fn C.vkp_spin_lock_irqsave(voidptr) uint
fn C.vkp_spin_unlock_irqrestore(voidptr, uint)
fn C.WARN_ON_ONCE(bool) bool
fn C.vinix_linuxkpi_network_dma_create(voidptr, u64) voidptr
fn C.vinix_linuxkpi_network_dma_masks(voidptr, u64, u64, u64) i32
fn C.vinix_linuxkpi_network_dma_map(voidptr, u64, voidptr, u64, i32, u64) u64
fn C.vinix_linuxkpi_network_dma_unmap(voidptr, u64, u64, u64, i32, u64) i32
fn C.vinix_linuxkpi_network_dma_sync_cpu(voidptr, u64, u64, u64, i32) i32
fn C.vinix_linuxkpi_network_dma_sync_device(voidptr, u64, u64, u64, i32) i32
fn C.vinix_linuxkpi_network_dma_alloc(voidptr, u64, u64, &u64, u64) voidptr
fn C.vinix_linuxkpi_network_dma_free(voidptr, u64, u64, voidptr, u64, u64) i32
fn C.vinix_linuxkpi_network_dma_begin_close(voidptr, u64) i32
fn C.vinix_linuxkpi_network_dma_finish_close(voidptr, u64, bool) i32
fn C.vinix_linuxkpi_network_dma_destroy(voidptr, u64) i32

@[c_extern]
__global C.GFP_KERNEL u32
@[c_extern]
__global C.GFP_ATOMIC u32
@[c_extern]
__global C.__GFP_ZERO u32
@[c_extern]
__global C.__GFP_NOWARN u32

enum DmaPhase {
	free
	reserved
	active
	closing
	retiring
	quarantined
}

struct DmaBinding {
mut:
	device voidptr
	native voidptr
	generation u64
	users u32
	streaming u64
	coherent u64
	phase DmaPhase
}

__global (
	network_dma_guard C.spinlock_t
	network_dma_devices [8]DmaBinding
)

fn dma_enter() uint {
	return C.vkp_spin_lock_irqsave(unsafe { &network_dma_guard })
}

fn dma_leave(flags uint) {
	C.vkp_spin_unlock_irqrestore(unsafe { &network_dma_guard }, flags)
}

fn dma_mask_bits(value C.vnd_u64) u64 {
	mut result := u64(0)
	unsafe { C.memcpy(&result, &value, 8) }
	return result
}

fn dma_bus_bits(value C.vnd_dma_addr) u64 {
	mut result := u64(0)
	unsafe { C.memcpy(&result, &value, 8) }
	return result
}

fn dma_native_bus(value u64) C.vnd_dma_addr {
	mut result := C.vnd_dma_addr{}
	unsafe { C.memcpy(&result, &value, 8) }
	return result
}

fn dma_direction_bits(value C.vnd_direction) i32 {
	mut result := i32(0)
	unsafe { C.memcpy(&result, &value, 4) }
	return result
}

// Attach and teardown are serialized by the native device gate. The owner
// initializes the original dma_mask pointer before attach and enables bus
// mastering afterward. Failed attach may retain quarantined ownership;
// checked removal must close it before destroying the Linux device record.
@[export: 'vinix_linuxkpi_dma_attach']
pub fn dma_attach(device &C.device, native_owner voidptr, generation u64) i32 {
	if device == unsafe { nil } || device.dma_mask == unsafe { nil }
		|| native_owner == unsafe { nil } || generation == 0 { return -22 }
	mut flags := dma_enter()
	mut index := -1
	for i in 0 .. 8 {
		entry := unsafe { &network_dma_devices[i] }
		if entry.phase != .free && entry.device == voidptr(device) {
			dma_leave(flags)
			return -16
		}
		if index < 0 && entry.phase == .free { index = i }
	}
	if index < 0 { dma_leave(flags); return -28 }
	mut slot := unsafe { &network_dma_devices[index] }
	unsafe {
		*slot = DmaBinding{
			device: voidptr(device)
			generation: generation
			phase: .reserved
		}
	}
	dma_leave(flags)
	native := C.vinix_linuxkpi_network_dma_create(native_owner, generation)
	if native == unsafe { nil } {
		flags = dma_enter()
		unsafe { *slot = DmaBinding{} }
		dma_leave(flags)
		return -12
	}
	mut streaming := dma_mask_bits(unsafe { *device.dma_mask })
	mut coherent := dma_mask_bits(device.coherent_dma_mask)
	if streaming == 0 { streaming = 0xffffffff }
	if coherent == 0 { coherent = 0xffffffff }
	status := C.vinix_linuxkpi_network_dma_masks(native, generation, streaming, coherent)
	if status != 0 {
		// No bus address was published. Still retain unexpected cleanup
		// failure rather than lose a handle to owned native storage.
		mut cleanup := C.vinix_linuxkpi_network_dma_begin_close(native, generation)
		if cleanup == 0 {
			cleanup = C.vinix_linuxkpi_network_dma_finish_close(native, generation, true)
		}
		if cleanup == 0 {
			cleanup = C.vinix_linuxkpi_network_dma_destroy(native, generation)
		}
		flags = dma_enter()
		if cleanup == 0 {
			unsafe { *slot = DmaBinding{} }
		} else {
			slot.native = native
			slot.phase = .quarantined
		}
		dma_leave(flags)
		return if cleanup == 0 { status } else { cleanup }
	}
	flags = dma_enter()
	slot.native = native
	slot.streaming = streaming
	slot.coherent = coherent
	unsafe {
		C.memcpy(device.dma_mask, &streaming, 8)
		C.memcpy(&device.coherent_dma_mask, &coherent, 8)
	}
	slot.phase = .active
	dma_leave(flags)
	return 0
}

fn dma_acquire(device &C.device, new_mapping bool) ?&DmaBinding {
	if device == unsafe { nil } { return none }
	flags := dma_enter()
	defer { dma_leave(flags) }
	for i in 0 .. 8 {
		mut slot := unsafe { &network_dma_devices[i] }
		if slot.device != voidptr(device) { continue }
		if slot.phase != .active && (new_mapping || slot.phase != .closing) { return none }
		if slot.users == ~u32(0) { return none }
		slot.users++
		return slot
	}
	return none
}

fn dma_put(slot &DmaBinding) {
	flags := dma_enter()
	unsafe { slot.users-- }
	dma_leave(flags)
}

fn dma_change_mask(device &C.device, value C.vnd_u64, coherent bool) i32 {
	if device == unsafe { nil } || device.dma_mask == unsafe { nil } { return -5 }
	mut slot := dma_acquire(device, true) or { return -5 }
	defer { dma_put(slot) }
	mask := dma_mask_bits(value)
	// Mask changes are serialized probe-time operations, before queues open.
	flags := dma_enter()
	stream_mask := if coherent { slot.streaming } else { mask }
	coherent_mask := if coherent { mask } else { slot.coherent }
	dma_leave(flags)
	result := C.vinix_linuxkpi_network_dma_masks(slot.native, slot.generation, stream_mask, coherent_mask)
	if result != 0 { return -5 }
	publish := dma_enter()
	slot.streaming = stream_mask
	slot.coherent = coherent_mask
	unsafe {
		C.memcpy(device.dma_mask, &stream_mask, 8)
		C.memcpy(&device.coherent_dma_mask, &coherent_mask, 8)
	}
	dma_leave(publish)
	return 0
}

@[export: 'dma_set_mask']
pub fn dma_set_mask(device &C.device, mask C.vnd_u64) i32 {
	return dma_change_mask(device, mask, false)
}

@[export: 'dma_set_coherent_mask']
pub fn dma_set_coherent_mask(device &C.device, mask C.vnd_u64) i32 {
	return dma_change_mask(device, mask, true)
}

@[export: 'dma_map_single_attrs']
pub fn dma_map_single(device &C.device, pointer voidptr, bytes uint,
	direction C.vnd_direction, attributes uint) C.vnd_dma_addr {
	slot := dma_acquire(device, true) or { return dma_native_bus(~u64(0)) }
	defer { dma_put(slot) }
	return dma_native_bus(C.vinix_linuxkpi_network_dma_map(slot.native, slot.generation,
		pointer, u64(bytes), dma_direction_bits(direction), u64(attributes)))
}

// The initial binding advertises linear MTU1500 packets. Page-fragment,
// jumbo and SG requests fail; no Linux page address is fabricated.
@[export: 'dma_map_page_attrs']
pub fn dma_map_page(device &C.device, page &C.page, offset uint, bytes uint,
	direction C.vnd_direction, attributes uint) C.vnd_dma_addr {
	return dma_native_bus(~u64(0))
}

@[export: 'dma_unmap_page_attrs']
pub fn dma_unmap_page(device &C.device, address C.vnd_dma_addr, bytes uint,
	direction C.vnd_direction, attributes uint) {
	slot := dma_acquire(device, false) or { C.WARN_ON_ONCE(true); return }
	defer { dma_put(slot) }
	status := C.vinix_linuxkpi_network_dma_unmap(slot.native, slot.generation,
		dma_bus_bits(address), u64(bytes), dma_direction_bits(direction), u64(attributes))
	C.WARN_ON_ONCE(status != 0)
}

@[export: 'dma_sync_single_for_cpu']
pub fn dma_sync_cpu(device &C.device, address C.vnd_dma_addr, bytes uint,
	direction C.vnd_direction) {
	slot := dma_acquire(device, false) or { C.WARN_ON_ONCE(true); return }
	defer { dma_put(slot) }
	status := C.vinix_linuxkpi_network_dma_sync_cpu(slot.native, slot.generation,
		dma_bus_bits(address), u64(bytes), dma_direction_bits(direction))
	C.WARN_ON_ONCE(status != 0)
}

@[export: 'dma_sync_single_for_device']
pub fn dma_sync_device(device &C.device, address C.vnd_dma_addr, bytes uint,
	direction C.vnd_direction) {
	slot := dma_acquire(device, false) or { C.WARN_ON_ONCE(true); return }
	defer { dma_put(slot) }
	status := C.vinix_linuxkpi_network_dma_sync_device(slot.native, slot.generation,
		dma_bus_bits(address), u64(bytes), dma_direction_bits(direction))
	C.WARN_ON_ONCE(status != 0)
}

@[export: 'dma_alloc_attrs']
pub fn dma_alloc(device &C.device, bytes uint, handle &C.vnd_dma_addr,
	gfp u32, attributes uint) voidptr {
	if handle == unsafe { nil } || gfp & ~(C.GFP_KERNEL | C.GFP_ATOMIC | C.__GFP_ZERO | C.__GFP_NOWARN) != 0 {
		return unsafe { nil }
	}
	slot := dma_acquire(device, true) or { return unsafe { nil } }
	defer { dma_put(slot) }
	// A typed C output pointer can escape V's local-address analysis.
	// This synchronous eight-byte result belongs on this calling stack.
	bus := unsafe { &u64(C.vinix_stack_alloc(sizeof(u64))) }
	unsafe { *bus = 0 }
	cpu := C.vinix_linuxkpi_network_dma_alloc(slot.native, slot.generation, u64(bytes),
		bus, u64(attributes))
	if cpu != unsafe { nil } {
		unsafe { C.memcpy(handle, bus, 8) }
	}
	return cpu
}

@[export: 'dma_free_attrs']
pub fn dma_free(device &C.device, bytes uint, cpu voidptr, address C.vnd_dma_addr,
	attributes uint) {
	slot := dma_acquire(device, false) or { C.WARN_ON_ONCE(true); return }
	defer { dma_put(slot) }
	status := C.vinix_linuxkpi_network_dma_free(slot.native, slot.generation,
		u64(bytes), cpu, dma_bus_bits(address), u64(attributes))
	C.WARN_ON_ONCE(status != 0)
}

@[export: 'vinix_linuxkpi_dma_begin_close']
pub fn dma_begin_close(device &C.device) i32 {
	if device == unsafe { nil } { return -22 }
	flags := dma_enter()
	mut found := &DmaBinding(unsafe { nil })
	for i in 0 .. 8 {
		entry := unsafe { &network_dma_devices[i] }
		if entry.device == voidptr(device) && entry.phase in [.active, .closing] {
			found = unsafe { &network_dma_devices[i] }
			break
		}
	}
	if found == unsafe { nil } { dma_leave(flags); return -19 }
	if found.users == ~u32(0) { dma_leave(flags); return -75 }
	found.phase = .closing
	found.users++
	dma_leave(flags)
	status := C.vinix_linuxkpi_network_dma_begin_close(found.native, found.generation)
	dma_put(found)
	return status
}

// A nonzero result retains both the native handle and the original Linux
// device association. Checked removal must not release either owner yet.
@[export: 'vinix_linuxkpi_dma_finish_close']
pub fn dma_finish_close(device &C.device, hardware_quiesced bool) i32 {
	if device == unsafe { nil } { return -22 }
	flags := dma_enter()
	mut slot := &DmaBinding(unsafe { nil })
	for i in 0 .. 8 {
		entry := unsafe { &network_dma_devices[i] }
		if entry.device == voidptr(device) && entry.phase in [.closing, .quarantined] {
			slot = unsafe { &network_dma_devices[i] }
			break
		}
	}
	if slot == unsafe { nil } { dma_leave(flags); return -19 }
	if slot.users != 0 { dma_leave(flags); return -16 }
	slot.phase = .retiring
	dma_leave(flags)
	mut status := C.vinix_linuxkpi_network_dma_finish_close(slot.native, slot.generation, hardware_quiesced)
	if status == 0 {
		status = C.vinix_linuxkpi_network_dma_destroy(slot.native, slot.generation)
	}
	release := dma_enter()
	if status == 0 {
		unsafe { *slot = DmaBinding{} }
	} else {
		slot.phase = .quarantined
	}
	dma_leave(release)
	return status
}
