@[has_globals]
module pagecache

import block.fence
import klock
import katomic
import memory

const max_registered_caches = 16
const max_sync_hooks = 8

pub type SyncHook = fn () bool

__global (
	registered_caches      [max_registered_caches]&Cache
	registered_caches_len  = int(0)
	registered_caches_lock klock.Lock
	reclaimer_registered   = bool(false)
	sync_hooks             [max_sync_hooks]SyncHook
	sync_hooks_len         = int(0)
)

// File-page caches above the backing-device cache must publish their writes
// before device-cache writeback starts. Hooks are permanent, allocation-free
// registrations; callbacks run with the registry lock released.
pub fn register_sync_hook(hook SyncHook) bool {
	registered_caches_lock.acquire()
	defer { registered_caches_lock.release() }
	for i := 0; i < sync_hooks_len; i++ {
		if sync_hooks[i] == hook { return true }
	}
	if sync_hooks_len == max_sync_hooks { return false }
	sync_hooks[sync_hooks_len] = hook
	sync_hooks_len++
	return true
}

// Filesystems register long-lived shared caches once their backing store has
// been validated. Cache objects are mount-lifetime allocations in Vinix, so a
// registry entry cannot outlive its target.
//
// The writeback callback and its context are recorded here as well. Without
// them a registered cache could only be reclaimed, never flushed: sync(2) and
// reboot(2) have no descriptor to recover them from, and dirty pages reached
// the device only when the LRU happened to evict them.
pub fn register_cache(cache &Cache, context voidptr, store IO, flush Flush) bool {
	if context == unsafe { nil } {
		return false
	}
	registered_caches_lock.acquire()
	defer { registered_caches_lock.release() }
	for i := 0; i < registered_caches_len; i++ {
		if voidptr(registered_caches[i]) == voidptr(cache) {
			return true
		}
	}
	if registered_caches_len == max_registered_caches {
		return false
	}
	if !reclaimer_registered {
		if !memory.register_reclaimer(reclaim_caches) {
			return false
		}
		memory.register_reclaimable(clean_pages)
		reclaimer_registered = true
	}
	mut target := unsafe { cache }
	target.writeback_context = context
	target.writeback = store
	target.writeback_flush = flush
	registered_caches[registered_caches_len] = target
	katomic.store(mut &registered_caches_len, registered_caches_len + 1)
	return true
}

// resident_bytes is the file data every registered cache holds, for meminfo's
// Cached line.
pub fn resident_bytes() u64 {
	registered_caches_lock.acquire()
	count := katomic.load(&registered_caches_len)
	registered_caches_lock.release()
	mut total := u64(0)
	for i := 0; i < count; i++ {
		mut cache := registered_caches[i]
		cache.l.acquire()
		total += u64(cache.resident) * page_bytes
		cache.l.release()
	}
	return total
}

// Write every registered cache's dirty pages back to its backing store. This
// is what sync(2), syncfs(2) and the shutdown path need: a filesystem whose
// pages are only flushed on eviction otherwise loses every small write when
// the machine restarts. Flushing continues past a failing cache so one broken
// device cannot strand the others, and the failure is still reported.
pub fn sync_all() bool {
	// Held, with nothing held, while writes are fenced off for an image of
	// memory: what a hook or a cache would write may not reach a disk now.
	fence.wait_open()
	registered_caches_lock.acquire()
	count := katomic.load(&registered_caches_len)
	hook_count := sync_hooks_len
	registered_caches_lock.release()

	mut ok := true
	for i := 0; i < hook_count; i++ {
		if !sync_hooks[i]() { ok = false }
	}
	for i := 0; i < count; i++ {
		mut cache := registered_caches[i]
		if cache.writeback_context == unsafe { nil } {
			continue
		}
		cache.sync(cache.writeback_context, cache.writeback) or { ok = false }
		// Complete the device's volatile-cache barrier even when another
		// cache, hook or write failed. Dirty software pages remain retryable.
		if cache.writeback_flush != unsafe { nil } {
			cache.writeback_flush(cache.writeback_context) or { ok = false }
		}
	}
	return ok
}

// What reclaim_caches() could give back when it gets to run, in physical
// pages: what the caches hold that is not waiting to be written. Read without
// their locks, which is the point of it: memory asks when a lock was taken.
fn clean_pages() u64 {
	count := katomic.load(&registered_caches_len)
	mut clean := u64(0)
	for i := 0; i < count; i++ {
		cache := registered_caches[i]
		resident := cache.resident
		dirty := cache.dirty_pages
		if resident > dirty {
			clean += u64(resident - dirty)
		}
	}
	return clean / (page_size / page_bytes)
}

// Physical pages, which is what the PMM asks for and what this answers with:
// the pages the caches' blocks actually gave back. Four 4 KiB blocks share a
// page on arm64 (blocks.v), and a page goes back only with the last of them,
// so blocks are taken a page's worth at a time until enough pages have gone,
// for at most three passes: blocks of a page another holds dirty never free it,
// and readers can take freed blocks back as fast as they go. Answering with
// the blocks taken, divided by four, told the PMM it had pages it did not.
fn reclaim_caches(wanted u64) u64 {
	start := katomic.load(&data_pages_freed)
	ratio := page_size / page_bytes
	count := katomic.load(&registered_caches_len)
	for pass := 0; pass < 3 && katomic.load(&data_pages_freed) - start < wanted; pass++ {
		missing := wanted - (katomic.load(&data_pages_freed) - start)
		budget := if missing > u64(-1) / ratio { u64(-1) } else { missing * ratio }
		mut taken := u64(0)
		for i := 0; i < count && taken < budget; i++ {
			mut cache := registered_caches[i]
			taken += cache.reclaim_clean(budget - taken)
		}
		if taken == 0 {
			break
		}
	}
	return katomic.load(&data_pages_freed) - start
}
