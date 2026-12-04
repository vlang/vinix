// SPDX-License-Identifier: GPL-2.0-only
// Existing direct-map translations remain boot-owned across driver rebind.
module memory

import limine

#include "linuxkpi_pci_mmio_native.h"

@[export: 'vinix_linuxkpi_pci_mmio_direct']
pub fn pci_mmio_direct(physical u64, length u64) voidptr {
	// The admitted I219 and 82574L register BARs are 32-bit apertures. Do not
	// invent an above-4-GiB mapping or alter a page belonging to normal RAM.
	if !vmm_initialised || physical < 0x100000 || length == 0
		|| length > 0x1000000 || physical >= 0x100000000
		|| length > u64(0x100000000) - physical {
		return unsafe { nil }
	}
	first := physical & ~u64(4095)
	end := (physical + length + 4095) & ~u64(4095)
	memmap := memmap_req.response
	if memmap == unsafe { nil } { return unsafe { nil } }
	for i := u64(0); i < memmap.entry_count; i++ {
		entry := unsafe { memmap.entries[i] }
		if entry.length == 0 { continue }
		if entry.base > ~u64(0) - entry.length { return unsafe { nil } }
		if entry.base < end && first < entry.base + entry.length
			&& entry.@type != limine.limine_memmap_reserved {
			return unsafe { nil }
		}
	}
	if end - 1 > ~u64(0) - higher_half { return unsafe { nil } }
	kernel_pagemap.l.acquire()
	defer { kernel_pagemap.l.release() }
	// First verify the entire boot-owned span without changing anything.
	// Non-RAM direct-map pages are base pages, never large RAM leaves.
	for page := first; page < end; page += 4096 {
		entry := kernel_pagemap.virt2pte(page + higher_half, false) or {
			return unsafe { nil }
		}
		pte := unsafe { *entry }
		if pte & pte_flags_mask != page
			|| pte & (pte_present | pte_writable) != (pte_present | pte_writable)
			|| pte & pte_user != 0 {
			return unsafe { nil }
		}
	}
	// One translation only: retain the native HHDM rather than create an
	// alias with a different cache type. PAT|PCD selects index 6, which
	// CPU initialization explicitly programs UC on every CPU. Entries 0..3
	// are firmware-preserved, so PWT|PCD alone is not a sufficient guarantee.
	// The caller completes the cache flush on every online CPU before use.
	flags := pte_present | pte_writable | pte_noexec | u64(0x90)
	for page := first; page < end; page += 4096 {
		entry := kernel_pagemap.virt2pte(page + higher_half, false) or {
			return unsafe { nil }
		}
		if unsafe { *entry } & (pte_present | pte_writable | pte_user
			| pte_noexec | u64(0x98)) == flags { continue }
		// Uses the existing synchronous global TLB invalidation. No Linux
		// PCI admission lock is held here. Existing tables need no allocation.
		kernel_pagemap.map_page_unlocked(page + higher_half, page, flags) or {
			return unsafe { nil }
		}
	}
	return unsafe { voidptr(physical + higher_half) }
}
