// SPDX-License-Identifier: GPL-2.0-only
// Required metadata allocations use real, checked native page ownership.
// Linux page descriptors remain unsupported by the bounded linear profile.
@[translated]
module networkheadercore

#include "linuxkpi_network_memory_v_contract.h"

@[typedef]
struct C.vnm_const_void {}
@[typedef]
struct C.vnm_const_page {}
@[typedef]
struct C.nodemask_t {}
struct C.folio {}

@[c_extern]
__global C.PAGE_SIZE uint

fn C.vinix_linuxkpi_page_size() uint
fn C.vinix_linuxkpi_may_sleep() bool
fn C.vkr_kvfree(voidptr)

const network_vmalloc_limit = uint(16 * 1024 * 1024)

fn network_virtual_allocation(size uint, zero bool) voidptr {
	// vmalloc is a process-context operation. Returning allocation failure
	// leaves the original driver's ordinary unwind paths in charge.
	if size == 0 || size > network_vmalloc_limit || !C.vinix_linuxkpi_may_sleep() {
		return unsafe { nil }
	}
	page := C.vinix_linuxkpi_page_size()
	if page != C.PAGE_SIZE || size > ~uint(0) - (page - 1) {
		return unsafe { nil }
	}
	rounded := (size + page - 1) & ~(page - 1)
	flags := C.GFP_KERNEL | (if zero { C.__GFP_ZERO } else { u32(0) })
	// The existing native kmalloc owns complete physical pages and aligns
	// to the least set bit of its requested size. Rounding to PAGE_SIZE
	// therefore guarantees vmalloc's page alignment and virtual continuity.
	// Physical continuity is an allowed stronger property, with fallible
	// allocation under fragmentation. No separate Linux vmap owner is made.
	return C.kmalloc(rounded, flags)
}

@[export: 'vmalloc']
pub fn network_vmalloc(size uint) voidptr {
	return network_virtual_allocation(size, false)
}

@[export: 'vzalloc']
pub fn network_vzalloc(size uint) voidptr {
	return network_virtual_allocation(size, true)
}

@[export: 'vfree']
pub fn network_vfree(pointer &C.vnm_const_void) {
	// Validate the original native allocation tag and full backing span
	// before freeing it. NULL has the Linux no-op semantics.
	C.vkr_kvfree(unsafe { voidptr(pointer) })
}

// e1000_setup_rctl clears RCTL_LPE at MTU <= ETH_DATA_LEN; packet split
// requires RCTL_LPE, and the jumbo selector requires MTU > 1518. The boundary
// fixes mtu/min_mtu/max_mtu at 1500 before ndo_open. Consequently no page
// descriptors are published. Alternate original callbacks still retain these
// symbols at link time: allocation reports failure, not synthetic ownership.
@[export: '__alloc_pages']
pub fn network_alloc_pages(flags u32, order u32, preferred_nid i32,
	nodemask &C.nodemask_t) &C.page {
	return unsafe { nil }
}

@[noreturn]
fn network_page_without_owner() {
	// These interfaces have no error result. A call with any page would
	// indicate a violated profile/lifetime boundary. Never guess a PFN or
	// release storage owned by another allocator.
	for {
		C.vinix_linuxkpi_bug(c'linuxkpi: unsupported Ethernet page owner', 0)
	}
}

@[export: '__folio_put']
pub fn network_folio_put(folio &C.folio) {
	network_page_without_owner()
}

@[export: 'vinix_linuxkpi_page_to_pfn']
pub fn network_page_to_pfn(page &C.vnm_const_page) uint {
	// The freestanding module generator can omit a callee's noreturn
	// attribute. Preserve nonreturning control flow in this ABI body too.
	for {
		network_page_without_owner()
	}
}
