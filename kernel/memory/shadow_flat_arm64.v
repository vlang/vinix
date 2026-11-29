module memory

import errno
import kbudget
import vmstorage

// A shadow map -- mmap's record of which physical page backs each page of a
// range, kept for the range and never walked by the MMU -- had three levels
// of tables like a process's map: three 16 KiB pages for a range of one page.
// A process maps hundreds of small ranges (every segment of every library),
// and the QEMU desktop kept 19 MB of shadow tables after boot.
//
// A shadow made with `flat_shadow` keeps its entries in one array instead,
// for the window of pages it has had mapped so far: top_level points at the
// array (a heap address, not a table's physical one), flat_base is the first
// page of the window and flat_count its length, flat_slots the entries the
// array has room for. A window that would pass flat_shadow_limit pages, where
// tables cost no more, is turned into tables. The entries are the same
// descriptors the tables would hold. The caller holds the map's lock, as for
// tables.
const flat_shadow_limit = u64(2048)

pub fn (pagemap &Pagemap) flat_active() bool {
	return pagemap.flat_shadow
}

fn flat_entries(pagemap &Pagemap) &u64 {
	return unsafe { &u64(pagemap.top_level) }
}

// The entries' storage, zeroed, charged to the map's account.
// Charged what the heap takes for it, as a table was charged its page.
fn flat_charge(slots u64) u64 {
	return vmstorage.allocation_bytes(slots * 8) or { slots * 8 }
}

fn (mut pagemap Pagemap) flat_take(slots u64) &u64 {
	bytes := slots * 8
	charge := flat_charge(slots)
	if pagemap.kernel_charge.owner.slot != 0 && !kbudget.grow(mut pagemap.kernel_charge, charge) {
		errno.set(errno.enomem)
		return unsafe { nil }
	}
	storage := malloc_packed_fallible(bytes)
	if storage == unsafe { nil } {
		if pagemap.kernel_charge.owner.slot != 0 {
			kbudget.shrink(mut pagemap.kernel_charge, charge)
		}
		errno.set(errno.enomem)
		return unsafe { nil }
	}
	unsafe { C.memset(storage, 0, bytes) }
	return unsafe { &u64(storage) }
}

fn (mut pagemap Pagemap) flat_give_back(storage &u64, slots u64) {
	if storage == unsafe { nil } {
		return
	}
	free(voidptr(storage))
	if pagemap.kernel_charge.owner.slot != 0 {
		kbudget.shrink(mut pagemap.kernel_charge, flat_charge(slots))
	}
}

// virt2pte() for a flat shadow: the entry for `virt`, the window grown to
// hold it when `allocate` asks.
fn (mut pagemap Pagemap) flat_entry(virt u64, allocate bool) ?&u64 {
	page := virt & ~(page_size - 1)
	mut entries := flat_entries(pagemap)
	if pagemap.flat_count != 0 && page >= pagemap.flat_base
		&& (page - pagemap.flat_base) / page_size < pagemap.flat_count {
		return unsafe { &entries[(page - pagemap.flat_base) / page_size] }
	}
	if !allocate {
		return none
	}
	low := if pagemap.flat_count == 0 || page < pagemap.flat_base { page } else { pagemap.flat_base }
	window_end := pagemap.flat_base + pagemap.flat_count * page_size
	high := if pagemap.flat_count == 0 || page + page_size > window_end {
		page + page_size
	} else {
		window_end
	}
	needed := (high - low) / page_size
	if needed > flat_shadow_limit {
		pagemap.flat_to_tables()?
		return pagemap.virt2pte(virt, true)
	}
	shift := if pagemap.flat_count == 0 { u64(0) } else { (pagemap.flat_base - low) / page_size }
	if needed > pagemap.flat_slots {
		mut slots := pagemap.flat_slots * 2
		if slots < 8 {
			slots = 8
		}
		if slots < needed {
			slots = needed
		}
		if slots > flat_shadow_limit {
			slots = flat_shadow_limit
		}
		grown := pagemap.flat_take(slots)
		if grown == unsafe { nil } {
			return none
		}
		if pagemap.flat_count != 0 {
			unsafe { C.memcpy(&grown[shift], entries, pagemap.flat_count * 8) }
		}
		pagemap.flat_give_back(entries, pagemap.flat_slots)
		pagemap.top_level = grown
		pagemap.flat_slots = slots
		entries = grown
	} else if shift != 0 {
		// Room enough: move the window's entries up to start at `low`. What
		// lies past the window is always zero.
		unsafe {
			C.memmove(&entries[shift], entries, pagemap.flat_count * 8)
			C.memset(entries, 0, shift * 8)
		}
	}
	pagemap.flat_base = low
	pagemap.flat_count = needed
	return unsafe { &entries[(page - low) / page_size] }
}

// Turn a flat shadow whose window has outgrown it into tables. On failure the
// flat entries are kept as they were.
fn (mut pagemap Pagemap) flat_to_tables() ? {
	entries := flat_entries(pagemap)
	base := pagemap.flat_base
	count := pagemap.flat_count
	slots := pagemap.flat_slots
	// The tables made below grow the charge a page at a time; a failure gives
	// back what they took, as freeing them does not.
	charged := pagemap.kernel_charge.bytes
	pagemap.flat_shadow = false
	pagemap.top_level = unsafe { nil }
	pagemap.flat_base = 0
	pagemap.flat_count = 0
	pagemap.flat_slots = 0
	mut failed := false
	for i := u64(0); i < count && !failed; i++ {
		entry := unsafe { entries[i] }
		if entry & 1 == 0 {
			continue
		}
		mut slot := pagemap.virt2pte(base + i * page_size, true) or {
			failed = true
			break
		}
		unsafe {
			*slot = entry
		}
	}
	if failed {
		failure := errno.get()
		free_pagemap_tables(mut pagemap)
		if pagemap.kernel_charge.owner.slot != 0 && pagemap.kernel_charge.bytes > charged {
			kbudget.shrink(mut pagemap.kernel_charge, pagemap.kernel_charge.bytes - charged)
		}
		pagemap.flat_shadow = true
		pagemap.top_level = entries
		pagemap.flat_base = base
		pagemap.flat_count = count
		pagemap.flat_slots = slots
		errno.set(failure)
		return none
	}
	pagemap.flat_give_back(entries, slots)
}

// free_pagemap_tables() for a flat shadow.
fn (mut pagemap Pagemap) flat_free() {
	pagemap.flat_give_back(flat_entries(pagemap), pagemap.flat_slots)
	pagemap.top_level = unsafe { nil }
	pagemap.flat_base = 0
	pagemap.flat_count = 0
	pagemap.flat_slots = 0
}

fn (pagemap &Pagemap) flat_bytes() u64 {
	return if pagemap.flat_slots == 0 { u64(0) } else { flat_charge(pagemap.flat_slots) }
}

// next_present(), resident_share() and residency() for a flat shadow.
fn (pagemap &Pagemap) flat_next_present(start u64, end u64) u64 {
	entries := flat_entries(pagemap)
	mut virt := start & ~(page_size - 1)
	if virt < pagemap.flat_base {
		virt = pagemap.flat_base
	}
	window_end := pagemap.flat_base + pagemap.flat_count * page_size
	for virt < end && virt < window_end {
		if unsafe { entries[(virt - pagemap.flat_base) / page_size] } & 1 != 0 {
			return virt
		}
		virt += page_size
	}
	return end
}

fn (pagemap &Pagemap) flat_residency(start u64, end u64) Residency {
	mut counted := Residency{}
	mut virt := pagemap.flat_next_present(start, end)
	for virt < end {
		pte := unsafe { flat_entries(pagemap)[(virt - pagemap.flat_base) / page_size] }
		refs := pmm_refcount_unlocked(voidptr(pte & pte_flags_mask))
		counted.resident += page_size
		if refs > 1 {
			counted.shared += page_size
			counted.share += page_size / refs
		} else {
			counted.share += page_size
		}
		virt = pagemap.flat_next_present(virt + page_size, end)
	}
	return counted
}
