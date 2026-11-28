module memory

import klock
import aarch64.cpu

// The kernel's tables (TTBR1) keep Limine's 4 KiB granule, while the PMM
// hands out 16 KiB pages. Giving each 4 KiB table a page of its own left
// three quarters of every one empty: the direct map of QEMU's first 4 GiB
// alone took 2048 tables, 32 MiB of RAM for 8 MiB of descriptors, and an
// Apple machine's RAM above 4 GiB as much again per 4 GiB of it. Four tables
// share a page instead. Kernel tables are never freed, so a page is simply
// carved up in order.
__global (
	kernel_table_lock klock.Lock
	// The next unused 4 KiB table of the page being carved, or 0 for none.
	kernel_table_next = u64(0)
)

fn take_kernel_table_slot() u64 {
	table := kernel_table_next
	if table != 0 {
		next := table + kernel_page_size
		kernel_table_next = if next % page_size == 0 { u64(0) } else { next }
	}
	return table
}

// A zeroed 4 KiB kernel table, or 0. `reclaim` lets the PMM run its
// reclaimers when it finds no free page; callers holding a lock a reclaimer
// may need pass false and reclaim themselves. No lock is held across the PMM.
fn kernel_table_alloc(reclaim bool) u64 {
	kernel_table_lock.acquire()
	table := take_kernel_table_slot()
	kernel_table_lock.release()
	if table != 0 {
		return table
	}
	page := if reclaim { u64(pmm_alloc_nozero_fallible(1)) } else { u64(try_alloc_nozero(1)) }
	if page == 0 {
		return 0
	}
	unsafe { C.memset(voidptr(page + higher_half), 0, page_size) }
	// The walker must not find a table before its zeroes.
	cpu.dsb_ishst()
	kernel_table_lock.acquire()
	if kernel_table_next == 0 {
		kernel_table_next = page + kernel_page_size
		kernel_table_lock.release()
		return page
	}
	// Another CPU refilled the slots meanwhile: use theirs, give this back.
	other := take_kernel_table_slot()
	kernel_table_lock.release()
	pmm_free(voidptr(page), 1)
	return other
}

// get_next_level for the kernel's 4 KiB tables, whose addresses are 4 KiB
// aligned rather than a whole page.
fn kernel_next_level(current_level u64, index u64, allocate bool) ?u64 {
	mut entry := unsafe { &u64(current_level + higher_half + index * 8) }
	if unsafe { *entry } & 1 != 0 {
		return unsafe { *entry } & kernel_pte_address_mask
	}
	if !allocate {
		return none
	}
	table := kernel_table_alloc(true)
	if table == 0 {
		return none
	}
	unsafe {
		*entry = table | arm64_pte_table
	}
	return table
}
