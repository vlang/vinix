// SPDX-License-Identifier: GPL-2.0-only
// Exceptional Linux void-API unwind must not release DMA-reachable storage.
module networkheadercore
#include "linuxkpi_network_dma_v_contract.h"

@[export: 'vinix_linuxkpi_dma_quarantine']
pub fn dma_quarantine(device &C.device) i32 {
	if device == unsafe { nil } { return -22 }
	flags := dma_enter()
	mut slot := &DmaBinding(unsafe { nil })
	for i in 0 .. 8 {
		entry := unsafe { &network_dma_devices[i] }
		if entry.device == voidptr(device) && entry.phase in [.active, .closing, .quarantined] {
			slot = unsafe { &network_dma_devices[i] }
			break
		}
	}
	if slot == unsafe { nil } { dma_leave(flags); return -19 }
	// Existing operations were admitted before this fence. Their release
	// cannot be revoked by closing admission; the caller must halt unsafe
	// unwind on -16 instead of treating it as a completed quarantine.
	// Publish rejection of new mappings, syncs, unmaps and frees before any
	// original Linux caller can continue its destructive error unwind.
	slot.phase = .quarantined
	if slot.users != 0 { dma_leave(flags); return -16 }
	slot.users++
	dma_leave(flags)
	mut status := C.vinix_linuxkpi_network_dma_begin_close(slot.native, slot.generation)
	if status == 0 {
		status = C.vinix_linuxkpi_network_dma_finish_close(slot.native, slot.generation, false)
		// The native core reports busy after retaining hardware-owned buffers.
		if status == -16 { status = 0 }
	}
	dma_put(slot)
	return status
}
