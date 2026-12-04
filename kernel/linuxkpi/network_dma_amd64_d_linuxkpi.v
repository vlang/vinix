// SPDX-License-Identifier: GPL-2.0-only
// Native storage and ordering backend for the Linux network DMA ABI.
// The PCI binding owner creates this while devcore serializes probe, before
// enabling bus mastering, and keeps it alive until all driver callers drain.
module linuxkpi

import devcore
import dma
import klock
import linuxkpi.dmacore
import memory

#include <string.h>
#include "linuxkpi_network_dma_native.h"

fn C.memcpy(voidptr, voidptr, uint) voidptr
fn C.memset(voidptr, int, uint) voidptr

struct NetworkDmaBinding {
mut:
	device &devcore.Device = unsafe { nil }
	guard klock.Lock
	core dmacore.Context
	generation u64
}

fn network_dma_lock(opaque voidptr) u64 {
	mut binding := unsafe { &NetworkDmaBinding(opaque) }
	binding.guard.acquire()
	// klock retains the interrupt state while it owns the guard.
	return 0
}

fn network_dma_unlock(opaque voidptr, flags u64) {
	mut binding := unsafe { &NetworkDmaBinding(opaque) }
	binding.guard.release()
}

fn network_dma_allocate(opaque voidptr, bytes u64) ?dmacore.Allocation {
	mut binding := unsafe { &NetworkDmaBinding(opaque) }
	buffer := dma.alloc_buffer(mut binding.device, bytes) or { return none }
	return dmacore.Allocation{
		cpu: unsafe { voidptr(buffer.virt) }
		bus: buffer.bus
		bytes: buffer.bytes
	}
}

fn network_dma_release(opaque voidptr, allocation dmacore.Allocation) {
	mut binding := unsafe { &NetworkDmaBinding(opaque) }
	dma.free_buffer(mut binding.device, dma.Buffer{
		virt: u64(allocation.cpu)
		bus: allocation.bus
		bytes: allocation.bytes
	})
}

fn network_dma_copy(opaque voidptr, destination voidptr, source voidptr, bytes u64) {
	unsafe { C.memcpy(destination, source, uint(bytes)) }
}

fn network_dma_zero(opaque voidptr, destination voidptr, bytes u64) {
	unsafe { C.memset(destination, 0, uint(bytes)) }
}

fn network_dma_barrier(opaque voidptr) {
	asm volatile amd64 {
		mfence
		; ; ; memory
	}
}

// native_device is a devcore.Device owned by the calling PCI binding, not a
// Linux struct device. The Linux façade must retain that association. Existing
// DMA ownership is refused so creating an adapter cannot take over a domain.
@[export: 'vinix_linuxkpi_network_dma_create']
fn network_dma_create(native_device voidptr, generation u64) voidptr {
	if native_device == unsafe { nil } || generation == 0 { return unsafe { nil } }
	mut device := unsafe { &devcore.Device(native_device) }
	if device.bus != .pci || device.pci == unsafe { nil } || device.driver == unsafe { nil }
		|| device.dma != unsafe { nil } {
		return unsafe { nil }
	}
	storage := memory.malloc_packed_fallible(sizeof(NetworkDmaBinding))
	if storage == unsafe { nil } { return unsafe { nil } }
	mut binding := unsafe { &NetworkDmaBinding(storage) }
	// Clear directly into owned storage; avoid a large temporary on the
	// small kernel stack when the mapping table is initialized.
	unsafe { C.memset(storage, 0, sizeof(NetworkDmaBinding)) }
	binding.device = device
	binding.generation = generation
	backend := dmacore.Backend{
		context: storage
		allocate: network_dma_allocate
		release: network_dma_release
		copy: network_dma_copy
		zero: network_dma_zero
		read_barrier: network_dma_barrier
		write_barrier: network_dma_barrier
		lock: network_dma_lock
		unlock: network_dma_unlock
	}
	if !binding.core.open(backend, generation) {
		memory.free(storage)
		return unsafe { nil }
	}
	// domain_of relies on probe serialization. Instantiate it now, rather
	// than racing two first allocations from TX/RX paths.
	dma.set_address_bits(mut device, 64)
	domain := unsafe { &dma.Domain(device.dma) }
	if domain.iommu != unsafe { nil } && domain.cookie == unsafe { nil } {
		binding.core.begin_close(generation)
		binding.core.finish_close(generation, true)
		memory.free(storage)
		return unsafe { nil }
	}
	return storage
}

// Native domain updates are serialized by the binding owner, before ndo_open.
// The more restrictive mask covers both kinds in the native allocator; the
// portable ledger independently checks each returned bus range.
@[export: 'vinix_linuxkpi_network_dma_masks']
fn network_dma_masks(opaque voidptr, generation u64, streaming u64, coherent u64) i32 {
	if opaque == unsafe { nil } { return dmacore.error_invalid }
	mut binding := unsafe { &NetworkDmaBinding(opaque) }
	if !binding.core.set_masks(generation, streaming, coherent) {
		return dmacore.error_invalid
	}
	mask := if streaming < coherent { streaming } else { coherent }
	mut bits := u8(0)
	mut remaining := mask
	for remaining != 0 {
		bits++
		remaining >>= 1
	}
	dma.set_address_bits(mut binding.device, bits)
	return 0
}

fn network_dma_direction(value i32) ?dmacore.Direction {
	return match value {
		0 { dmacore.Direction.bidirectional }
		1 { dmacore.Direction.to_device }
		2 { dmacore.Direction.from_device }
		else { none }
	}
}

@[export: 'vinix_linuxkpi_network_dma_map']
fn network_dma_map(opaque voidptr, generation u64, cpu_address voidptr,
	bytes u64, direction i32, attributes u64) u64 {
	if opaque == unsafe { nil } || attributes != 0 { return dmacore.mapping_error }
	kind := network_dma_direction(direction) or { return dmacore.mapping_error }
	mut binding := unsafe { &NetworkDmaBinding(opaque) }
	bus, _ := binding.core.map(generation, cpu_address, bytes, kind)
	return bus
}

@[export: 'vinix_linuxkpi_network_dma_unmap']
fn network_dma_unmap(opaque voidptr, generation u64, bus u64,
	bytes u64, direction i32, attributes u64) i32 {
	if opaque == unsafe { nil } || attributes != 0 { return dmacore.error_invalid }
	kind := network_dma_direction(direction) or { return dmacore.error_invalid }
	mut binding := unsafe { &NetworkDmaBinding(opaque) }
	return binding.core.unmap(generation, bus, bytes, kind)
}

@[export: 'vinix_linuxkpi_network_dma_sync_cpu']
fn network_dma_sync_cpu(opaque voidptr, generation u64, bus u64,
	bytes u64, direction i32) i32 {
	if opaque == unsafe { nil } { return dmacore.error_invalid }
	kind := network_dma_direction(direction) or { return dmacore.error_invalid }
	mut binding := unsafe { &NetworkDmaBinding(opaque) }
	return binding.core.sync_for_cpu(generation, bus, bytes, kind)
}

@[export: 'vinix_linuxkpi_network_dma_sync_device']
fn network_dma_sync_device(opaque voidptr, generation u64, bus u64,
	bytes u64, direction i32) i32 {
	if opaque == unsafe { nil } { return dmacore.error_invalid }
	kind := network_dma_direction(direction) or { return dmacore.error_invalid }
	mut binding := unsafe { &NetworkDmaBinding(opaque) }
	return binding.core.sync_for_device(generation, bus, bytes, kind)
}

// DMA_ATTR_NO_WARN is accepted: allocation failures are already silent. No
// other Linux DMA attribute is claimed. The output handle changes only after
// a successful allocation.
@[export: 'vinix_linuxkpi_network_dma_alloc']
fn network_dma_alloc(opaque voidptr, generation u64, bytes u64,
	bus_out &u64, attributes u64) voidptr {
	if opaque == unsafe { nil } || bus_out == unsafe { nil } || attributes & ~u64(256) != 0 {
		return unsafe { nil }
	}
	mut binding := unsafe { &NetworkDmaBinding(opaque) }
	buffer, status := binding.core.alloc_coherent(generation, bytes)
	if status != 0 { return unsafe { nil } }
	unsafe { *bus_out = buffer.bus }
	return buffer.cpu
}

@[export: 'vinix_linuxkpi_network_dma_free']
fn network_dma_free(opaque voidptr, generation u64, bytes u64,
	cpu_address voidptr, bus u64, attributes u64) i32 {
	if opaque == unsafe { nil } || attributes & ~u64(256) != 0 { return dmacore.error_invalid }
	mut binding := unsafe { &NetworkDmaBinding(opaque) }
	return binding.core.free_coherent(generation, dmacore.Buffer{cpu_address, bus, bytes})
}

@[export: 'vinix_linuxkpi_network_dma_begin_close']
fn network_dma_begin_close(opaque voidptr, generation u64) i32 {
	if opaque == unsafe { nil } { return dmacore.error_invalid }
	mut binding := unsafe { &NetworkDmaBinding(opaque) }
	return binding.core.begin_close(generation)
}

// This must precede devcore's domain release. A nonzero result requires the
// checked-removal path to retain the binding, including this storage/domain.
@[export: 'vinix_linuxkpi_network_dma_finish_close']
fn network_dma_finish_close(opaque voidptr, generation u64, quiesced bool) i32 {
	if opaque == unsafe { nil } { return dmacore.error_invalid }
	mut binding := unsafe { &NetworkDmaBinding(opaque) }
	return binding.core.finish_close(generation, quiesced)
}

// The owner has drained every external caller before destroying the handle.
// Quarantined/live contexts deliberately refuse destruction.
@[export: 'vinix_linuxkpi_network_dma_destroy']
fn network_dma_destroy(opaque voidptr, generation u64) i32 {
	if opaque == unsafe { nil } { return dmacore.error_invalid }
	mut binding := unsafe { &NetworkDmaBinding(opaque) }
	view := binding.core.snapshot()
	if view.generation != generation || view.state != .closed || view.operations != 0 || view.mappings != 0 {
		return dmacore.error_busy
	}
	memory.free(opaque)
	return 0
}
