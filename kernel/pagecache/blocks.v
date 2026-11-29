@[has_globals]
module pagecache

import klock
import katomic
import memory

// Where a machine's page is larger than a cache block (16 KiB on arm64, four
// blocks), the blocks came from the heap's 5392-byte class, three to a page
// and each with 1296 bytes nobody used: a quarter of the memory the cache
// held was overhead, 15 MB of the desktop's 61 after boot. A page is now cut
// into blocks itself.
//
// The PMM's reference count of a page counts its blocks in use, so that the
// page goes back when the last of them does. Its free blocks wait on
// `free_blocks`, linked through their own first bytes; when the last block in
// use is freed the others are taken off that list before the page is.
// Everything here is done holding `blocks_lock`, the PMM aside: it may run
// the cache reclaimers, which free blocks.

struct FreeBlock {
mut:
	next     &FreeBlock = unsafe { nil }
	previous &FreeBlock = unsafe { nil }
}

__global (
	blocks_lock klock.Lock
	free_blocks = &FreeBlock(unsafe { nil })
	// Pages of cached data given back to the PMM, for the reclaimer to count
	// what it freed rather than the blocks it took.
	data_pages_freed = u64(0)
)

fn push_free_block(address u64) {
	mut block := unsafe { &FreeBlock(address) }
	block.previous = unsafe { nil }
	block.next = free_blocks
	if free_blocks != unsafe { nil } {
		free_blocks.previous = block
	}
	free_blocks = block
}

fn unlink_free_block(address u64) {
	mut block := unsafe { &FreeBlock(address) }
	if block.previous != unsafe { nil } {
		block.previous.next = block.next
	} else {
		free_blocks = block.next
	}
	if block.next != unsafe { nil } {
		block.next.previous = block.previous
	}
}

// The physical page a block is part of.
fn block_page(address u64) u64 {
	return (address - higher_half) & ~(page_size - 1)
}

// A zeroed block, or nil when memory has run out.
fn alloc_block() &u8 {
	blocks_lock.acquire()
	if free_blocks != unsafe { nil } {
		address := u64(free_blocks)
		unlink_free_block(address)
		if !memory.pmm_retain(voidptr(block_page(address)), 1) {
			blocks_lock.release()
			panic('page cache: a block of a free page')
		}
		blocks_lock.release()
		unsafe { C.memset(voidptr(address), 0, page_bytes) }
		return unsafe { &u8(address) }
	}
	blocks_lock.release()

	physical := memory.pmm_alloc_nozero_fallible(1)
	if physical == unsafe { nil } {
		return unsafe { nil }
	}
	// Its count of 1 is the block handed out; the others are free.
	base := u64(physical) + higher_half
	blocks_lock.acquire()
	for offset := page_bytes; offset < page_size; offset += page_bytes {
		push_free_block(base + offset)
	}
	blocks_lock.release()
	unsafe { C.memset(voidptr(base), 0, page_bytes) }
	return unsafe { &u8(base) }
}

fn free_block(data &u8) {
	address := u64(data)
	page := block_page(address)
	blocks_lock.acquire()
	if memory.pmm_refcount(voidptr(page)) == 1 {
		// The last block in use: the rest are on the list.
		base := page + higher_half
		for offset := u64(0); offset < page_size; offset += page_bytes {
			if base + offset != address {
				unlink_free_block(base + offset)
			}
		}
		blocks_lock.release()
		memory.pmm_free(voidptr(page), 1)
		katomic.inc(mut &data_pages_freed)
		return
	}
	push_free_block(address)
	// Only drops the count: other blocks of the page are in use.
	memory.pmm_free(voidptr(page), 1)
	blocks_lock.release()
}
