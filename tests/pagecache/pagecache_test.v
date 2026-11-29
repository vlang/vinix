// Copyright (c) 2026 Alexander Medvednikov. All rights reserved.
// Use of this source code is governed by a GPL v2 license
// that can be found in the LICENSE file.

module pagecache

import errno
import memory
import time

struct Device {
mut:
	bytes       []u8
	reads       int
	writes      int
	fail_read   bool
	fail_write  bool
	short_read  bool
	short_write bool
	// Set to watch what the cache allows while a page is being written.
	cache          &Cache = unsafe { nil }
	unlocked       int
	during_write   fn (mut d Device) = unsafe { nil }
	entered        chan bool
	proceed        chan bool
	hold_next      bool
}

fn device(size int) &Device {
	mut d := &Device{bytes: []u8{len: size}}
	for i in 0 .. size { d.bytes[i] = u8(i % 251) }
	return d
}

fn load(context voidptr, buf voidptr, loc u64, count u64) ?i64 {
	mut d := unsafe { &Device(context) }
	d.reads++
	if d.fail_read { errno.set(errno.eio); return none }
	assert loc <= u64(d.bytes.len) && count <= u64(d.bytes.len) - loc
	amount := if d.short_read { count / 2 } else { count }
	if amount != 0 { unsafe { C.memcpy(buf, &d.bytes[int(loc)], amount) } }
	return i64(amount)
}

fn store(context voidptr, buf voidptr, loc u64, count u64) ?i64 {
	mut d := unsafe { &Device(context) }
	d.writes++
	if d.cache != unsafe { nil } {
		mut cache := unsafe { d.cache }
		if cache.l.test_and_acquire() {
			cache.l.release()
			d.unlocked++
			if d.during_write != unsafe { nil } {
				hook := d.during_write
				d.during_write = unsafe { nil }
				hook(mut d)
			}
		}
	}
	if d.hold_next {
		d.hold_next = false
		d.entered <- true
		_ := <-d.proceed
	}
	if d.fail_write { errno.set(errno.eio); return none }
	assert loc <= u64(d.bytes.len) && count <= u64(d.bytes.len) - loc
	amount := if d.short_write { count / 2 } else { count }
	if amount != 0 { unsafe { C.memcpy(&d.bytes[int(loc)], buf, amount) } }
	return i64(amount)
}

fn read_bytes(mut cache Cache, d &Device, loc int, count int) []u8 {
	mut out := []u8{len: count}
	mut ptr := voidptr(0)
	if count != 0 { ptr = unsafe { voidptr(&out[0]) } }
	got := cache.read(voidptr(d), load, store, ptr, u64(loc), u64(count), u64(d.bytes.len)) or {
		panic('unexpected cache read failure')
	}
	assert got == count
	return out
}

fn write_bytes(mut cache Cache, d &Device, loc int, bytes []u8) {
	mut ptr := voidptr(0)
	if bytes.len != 0 { ptr = unsafe { voidptr(&bytes[0]) } }
	got := cache.write(voidptr(d), load, store, ptr, u64(loc), u64(bytes.len), u64(d.bytes.len)) or {
		panic('unexpected cache write failure')
	}
	assert got == bytes.len
}

fn test_journal_publication_refreshes_clean_residency_without_writeback() {
	mut d := device(8192)
	mut cache := &Cache{capacity: 2}
	_ := read_bytes(mut cache, d, 0, 4096)
	mut replacement := [4096]u8{}
	unsafe { C.memset(&replacement[0], 0xb3, replacement.len) }
	assert store(d, &replacement[0], 0, 4096) or { -1 } == 4096
	assert cache.publish_durable(&replacement[0], 0, 4096)
	assert read_bytes(mut cache, d, 0, 8) == [u8(0xb3), 0xb3, 0xb3, 0xb3, 0xb3, 0xb3, 0xb3, 0xb3]
	assert cache.dirty_pages == 0 && cache.resident == 1
	assert cache.publish_durable(&replacement[0], 4096, 4096)
	assert cache.resident == 1
	assert !cache.publish_durable(&replacement[0], 1, 4096)
	write_bytes(mut cache, d, 0, [u8(0x42)])
	assert !cache.publish_durable(&replacement[0], 0, 4096)
	assert read_bytes(mut cache, d, 0, 1) == [u8(0x42)]
	cache.release(d, store) or { assert false }
}

// The cache keeps residency as an intrusive list, so a test that cares about
// eviction order walks it rather than indexing an array.
fn resident_pages(cache &Cache) []&Page {
	mut ordered := []&Page{}
	mut page := cache.lru_first
	for page != unsafe { nil } {
		ordered << page
		page = page.lru_next
	}
	return ordered
}

// The dirty list must hold exactly the resident pages that are dirty.
fn dirty_list_matches(cache &Cache) bool {
	mut listed := 0
	mut page := cache.dirty_first
	for page != unsafe { nil } {
		if !page.dirty {
			return false
		}
		listed++
		page = page.dirty_next
	}
	return listed == cache.dirty_pages
		&& listed == resident_pages(cache).filter(it.dirty).len
}

fn test_hits_cross_page_writes_and_writeback() {
	mut d := device(3 * 4096)
	mut cache := Cache{capacity: 3}
	defer { cache.release(voidptr(d), store) or { panic('release failed') } }
	assert read_bytes(mut cache, d, 511, 20) == d.bytes[511..531]
	assert read_bytes(mut cache, d, 1000, 10) == d.bytes[1000..1010]
	assert d.reads == 1
	before := d.bytes.clone()
	payload := []u8{len: 33, init: 0xa5}
	write_bytes(mut cache, d, 4090, payload)
	assert d.bytes == before
	assert d.writes == 0
	assert read_bytes(mut cache, d, 4090, 33) == payload
	assert read_bytes(mut cache, d, 4089, 1)[0] == before[4089]
	assert read_bytes(mut cache, d, 4123, 1)[0] == before[4123]
	cache.sync(voidptr(d), store) or { panic('sync failed') }
	assert d.bytes[4090..4123] == payload
	assert d.bytes[..4090] == before[..4090]
	assert d.bytes[4123..] == before[4123..]
	// Both pages are dirty and consecutive, so they go out as one request.
	assert d.writes == 1
	cache.sync(voidptr(d), store) or { panic('clean sync failed') }
	assert d.writes == 1
}

fn test_full_replacement_and_device_tail_need_no_read() {
	mut d := device(4096 + 512)
	mut cache := Cache{capacity: 2}
	defer { cache.release(voidptr(d), store) or { panic('release failed') } }
	write_bytes(mut cache, d, 0, []u8{len: 4096, init: 0x21})
	write_bytes(mut cache, d, 4096, []u8{len: 512, init: 0x43})
	assert d.reads == 0
	cache.sync(voidptr(d), store) or { panic('sync failed') }
	assert d.bytes[..4096] == []u8{len: 4096, init: 0x21}
	assert d.bytes[4096..] == []u8{len: 512, init: 0x43}
}

fn test_failed_and_short_fills_are_not_published() {
	mut d := device(4096)
	mut cache := Cache{}
	defer { cache.release(voidptr(d), store) or { panic('release failed') } }
	mut out := u8(0)
	for short in [false, true] {
		d.fail_read = !short
		d.short_read = short
		mut failed := false
		cache.read(voidptr(d), load, store, &out, 0, 1, 4096) or { failed = true }
		assert failed
		assert cache.resident == 0
	}
	d.fail_read = false
	d.short_read = false
	assert read_bytes(mut cache, d, 0, 20) == d.bytes[..20]
	assert d.reads == 3
}

// EXT2 publishes an inode header or pointer in a single aligned cache page.
// A failed acquisition must precede every byte of the replacement.
fn test_single_page_metadata_write_failure_publishes_no_partial_bytes() {
	mut d := device(8192)
	mut cache := Cache{capacity: 1}
	defer { cache.release(voidptr(d), store) or { panic('release failed') } }
	payload := [128]u8{init: 0x9a}
	for short in [false, true] {
		d.fail_read = !short
		d.short_read = short
		mut failed := false
		cache.write(voidptr(d), load, store, unsafe { &payload[0] }, 128, 128, 8192) or { failed = true }
		assert failed && cache.resident == 0
		for i in 128 .. 256 { assert d.bytes[i] == u8(i % 251) }
	}
	d.fail_read = false; d.short_read = false
	write_bytes(mut cache, d, 0, []u8{len: 4096, init: 0x71})
	d.fail_write = true
	mut failed := false
	cache.write(voidptr(d), load, store, unsafe { &payload[0] }, 4096 + 128, 128, 8192) or { failed = true }
	assert failed && cache.resident == 1 && resident_pages(cache)[0].index == 0
	for i in 4096 + 128 .. 4096 + 256 { assert d.bytes[i] == u8(i % 251) }
	d.fail_write = false
	assert read_bytes(mut cache, d, 4096 + 128, 128) == d.bytes[4096 + 128 .. 4096 + 256]
}

fn test_failed_eviction_retains_dirty_victim_and_retry() {
	mut d := device(8192)
	mut cache := Cache{capacity: 1}
	defer { cache.release(voidptr(d), store) or { panic('release failed') } }
	payload := []u8{len: 4096, init: 0x71}
	write_bytes(mut cache, d, 0, payload)
	d.fail_write = true
	mut out := u8(0)
	mut failed := false
	cache.read(voidptr(d), load, store, &out, 4096, 1, 8192) or { failed = true }
	assert failed
	assert cache.resident == 1 && resident_pages(cache)[0].index == 0 && resident_pages(cache)[0].dirty
	assert read_bytes(mut cache, d, 0, 4096) == payload
	d.fail_write = false
	assert read_bytes(mut cache, d, 4096, 1) == d.bytes[4096..4097]
	assert d.bytes[..4096] == payload
	assert cache.resident == 1 && resident_pages(cache)[0].index == 1
}

fn test_failed_and_short_sync_are_retryable() {
	mut d := device(2 * 4096)
	mut cache := Cache{}
	defer { cache.release(voidptr(d), store) or { panic('release failed') } }
	payload := []u8{len: 2 * 4096, init: 0x82}
	write_bytes(mut cache, d, 0, payload)
	for short in [false, true] {
		d.fail_write = !short
		d.short_write = short
		mut failed := false
		cache.sync(voidptr(d), store) or { failed = true }
		// The pages went as one run, and all of it stays dirty.
		assert failed && resident_pages(cache).all(it.dirty && !it.writeback)
		assert dirty_list_matches(cache)
		assert read_bytes(mut cache, d, 0, 2 * 4096) == payload
	}
	d.fail_write = false
	d.short_write = false
	cache.sync(voidptr(d), store) or { panic('retry failed') }
	assert d.bytes == payload
	assert resident_pages(cache).all(!it.dirty)
}

fn test_discard_preserves_dirty_and_partial_pages() {
	mut d := device(8192)
	mut cache := Cache{capacity: 2}
	defer { cache.release(voidptr(d), store) or { panic('release failed') } }
	read_bytes(mut cache, d, 0, 8192)
	cache.discard(1, 8190)
	assert cache.resident == 2
	write_bytes(mut cache, d, 0, [u8(99)])
	cache.discard(0, 8192)
	assert cache.resident == 1 && resident_pages(cache)[0].dirty
	cache.sync(voidptr(d), store) or { panic('sync failed') }
	cache.discard(0, 8192)
	assert cache.resident == 0
	reads := d.reads
	assert read_bytes(mut cache, d, 0, 1) == [u8(99)]
	assert d.reads == reads + 1
}

fn test_reclaim_drops_only_clean_lru_pages() {
	mut d := device(4 * 4096)
	mut cache := Cache{capacity: 4}
	assert read_bytes(mut cache, d, 0, 1)[0] == d.bytes[0]
	assert read_bytes(mut cache, d, 4096, 1)[0] == d.bytes[4096]
	write_bytes(mut cache, d, 8192, [u8(0xaa)])
	assert cache.resident == 3
	assert cache.reclaim_clean(1) == 1
	assert cache.resident == 2
	assert resident_pages(cache)[0].index == 1
	assert resident_pages(cache)[1].index == 2
	assert resident_pages(cache)[1].dirty
	assert cache.reclaim_clean(8) == 1
	assert cache.resident == 1
	assert resident_pages(cache)[0].dirty
	cache.release(voidptr(d), store) or { panic('release failed') }
}

fn test_lru_and_bounded_prefetch() {
	mut d := device(10 * 4096)
	mut cache := Cache{capacity: 2}
	defer { cache.release(voidptr(d), store) or { panic('release failed') } }
	cache.prefetch(voidptr(d), load, store, 0, u64(d.bytes.len), u64(d.bytes.len))
	assert cache.resident == 2 && d.reads == 1
	read_bytes(mut cache, d, 0, 1)
	read_bytes(mut cache, d, 8192, 1)
	assert resident_pages(cache)[0].index == 0 && resident_pages(cache)[1].index == 2
	write_bytes(mut cache, d, 0, [u8(7)])
	read_bytes(mut cache, d, 8192, 1) // Dirty page is now LRU.
	reads := d.reads
	cache.prefetch(voidptr(d), load, store, 12288, 4096, u64(d.bytes.len))
	assert d.reads == reads && d.writes == 0
	assert cache.resident == 2
}

fn test_clustered_prefetch_preserves_hits_and_device_tail() {
	mut d := device(67 * 4096 + 137)
	mut cache := Cache{capacity: 80}
	defer { cache.release(voidptr(d), store) or { panic('release failed') } }
	cache.prefetch(voidptr(d), load, store, 0, u64(d.bytes.len), u64(d.bytes.len))
	assert d.reads == 3 && cache.resident == 68
	assert read_bytes(mut cache, d, 0, d.bytes.len) == d.bytes
	assert d.reads == 3
	// An acknowledged dirty page inside the hint range is not overwritten by
	// the backing disk; it divides missing pages into separate fill runs.
	cache.discard(0, u64(d.bytes.len))
	write_bytes(mut cache, d, 5 * 4096, []u8{len: 4096, init: 0xa7})
	reads := d.reads
	cache.prefetch(voidptr(d), load, store, 0, 10 * 4096, u64(d.bytes.len))
	assert d.reads == reads + 2 && d.writes == 0
	assert read_bytes(mut cache, d, 5 * 4096, 4096) == []u8{len: 4096, init: 0xa7}
}

fn test_clustered_prefetch_failure_publishes_no_partial_data() {
	mut d := device(8 * 4096)
	mut cache := Cache{capacity: 8}
	defer { cache.release(voidptr(d), store) or { panic('release failed') } }
	d.short_read = true
	cache.prefetch(voidptr(d), load, store, 0, u64(d.bytes.len), u64(d.bytes.len))
	assert cache.resident == 0 && cache.lru_first == unsafe { nil }
	d.short_read = false
	d.fail_read = true
	cache.prefetch(voidptr(d), load, store, 0, u64(d.bytes.len), u64(d.bytes.len))
	assert cache.resident == 0 && cache.dirty_pages == 0
	d.fail_read = false
	cache.prefetch(voidptr(d), load, store, 0, u64(d.bytes.len), u64(d.bytes.len))
	assert cache.resident == 8
	assert read_bytes(mut cache, d, 0, d.bytes.len) == d.bytes
}

fn test_clustered_prefetch_allocation_failures_keep_owned_prefix() {
	for failure in 0 .. 4 {
		mut d := device(8 * 4096)
		mut cache := Cache{capacity: 8}
		before := memory.live_pmm
		memory.packed_left = match failure { 0 { 0 } 1 { 1 } 2 { 4 } else { -1 } }
		memory.pmm_left = if failure == 3 { 2 } else { -1 }
		cache.prefetch(voidptr(d), load, store, 0, u64(d.bytes.len), u64(d.bytes.len))
		// Blocks to a page: 1 with 4 KiB pages, 4 with 16 KiB ones, where the
		// two pages failure 3 allows hold all eight blocks.
		blocks := int(page_size / page_bytes)
		expected := match failure {
			2 { 3 }
			3 { if 2 * blocks < 8 { 2 * blocks } else { 8 } }
			else { 0 }
		}
		assert cache.resident == expected
		assert memory.live_pmm == before + (expected + blocks - 1) / blocks
		memory.packed_left = -1
		memory.pmm_left = -1
		cache.prefetch(voidptr(d), load, store, 0, u64(d.bytes.len), u64(d.bytes.len))
		assert cache.resident == 8
		assert read_bytes(mut cache, d, 0, d.bytes.len) == d.bytes
		cache.release(voidptr(d), store) or { panic('release failed') }
		assert memory.live_pmm == before
	}
}

fn test_bounds_binding_zero_length_and_release_failure() {
	mut d := device(4096)
	mut other := device(4096)
	mut cache := Cache{}
	assert read_bytes(mut cache, d, 4096, 0).len == 0
	mut out := u8(0)
	for pair in [[u64(4096), u64(1)], [u64(-1), u64(2)], [u64(1), u64(-1)]] {
		mut failed := false
		cache.read(voidptr(d), load, store, &out, pair[0], pair[1], 4096) or { failed = true }
		assert failed
	}
	mut failed := false
	cache.read(voidptr(other), load, store, &out, 0, 1, 4096) or { failed = true }
	assert failed
	write_bytes(mut cache, d, 0, [u8(100)])
	d.fail_write = true
	failed = false
	cache.release(voidptr(d), store) or { failed = true }
	assert failed && cache.resident == 1 && cache.lru_first.dirty
	d.fail_write = false
	cache.release(voidptr(d), store) or { panic('release retry failed') }
	assert cache.resident == 0
	assert read_bytes(mut cache, other, 0, 1) == other.bytes[..1]
	cache.release(voidptr(other), store) or { panic('release failed') }
}

fn test_randomized_transfers_match_byte_model_under_pressure() {
	mut d := device(7 * 4096 + 512)
	mut expected := d.bytes.clone()
	mut cache := Cache{capacity: 3}
	mut seed := u64(0x12345678)
	for step in 0 .. 400 {
		seed ^= seed << 13
		seed ^= seed >> 7
		seed ^= seed << 17
		loc := int(seed % u64(expected.len))
		mut count := int((seed >> 17) % 7000) + 1
		if count > expected.len - loc { count = expected.len - loc }
		if step % 3 != 0 {
			payload := []u8{len: count, init: u8(seed & 255)}
			write_bytes(mut cache, d, loc, payload)
			for i in 0 .. count { expected[loc + i] = payload[i] }
		} else {
			assert read_bytes(mut cache, d, loc, count) == expected[loc..loc + count]
		}
		if step % 23 == 0 { cache.sync(voidptr(d), store) or { panic('sync failed') } }
		if step % 27 == 0 { cache.discard(0, u64(expected.len)) }
		assert cache.resident <= 3
		assert dirty_list_matches(cache)
	}
	cache.release(voidptr(d), store) or { panic('release failed') }
	assert d.bytes == expected
}

// Writeback is a device round trip, and the cache lock is the one every read
// of the disk waits for. sync writes each page with it free, so a system disk
// with a full cache of dirty pages does not stop everything that reads it.
fn test_sync_writes_with_the_lock_free() {
	pages := int(max_run_pages) + 8
	mut d := device(pages * 4096)
	mut cache := Cache{capacity: pages}
	d.cache = &cache
	for page in 0 .. pages {
		if page != pages - 2 {
			write_bytes(mut cache, d, page * 4096, []u8{len: 4096, init: u8(page + 1)})
		}
	}
	cache.sync(voidptr(d), store) or { panic('sync failed') }
	// Consecutive dirty pages go out together, as many as a request takes; a
	// page that is not dirty ends a run.
	assert d.writes == 3
	assert d.unlocked == 3
	for page in 0 .. pages {
		expected := if page == pages - 2 { u8((page * 4096) % 251) } else { u8(page + 1) }
		assert d.bytes[page * 4096] == expected
		assert d.bytes[page * 4096 + 4095] == if page == pages - 2 {
			u8((page * 4096 + 4095) % 251)
		} else {
			u8(page + 1)
		}
	}
	assert resident_pages(cache).all(!it.dirty && !it.writeback)
	d.cache = unsafe { nil }
	cache.release(voidptr(d), store) or { panic('release failed') }
}

fn rewrite_first_page(mut d Device) {
	mut cache := unsafe { d.cache }
	write_bytes(mut cache, d, 0, []u8{len: 4096, init: 0x22})
}

// The copy on its way to the device predates a write made meanwhile, so the
// page stays dirty and the next sync carries the newer bytes.
fn test_write_during_writeback_leaves_the_page_dirty() {
	mut d := device(4096)
	mut cache := Cache{capacity: 2}
	d.cache = &cache
	write_bytes(mut cache, d, 0, []u8{len: 4096, init: 0x11})
	d.during_write = rewrite_first_page
	cache.sync(voidptr(d), store) or { panic('sync failed') }
	assert d.bytes == []u8{len: 4096, init: 0x11}
	assert resident_pages(cache)[0].dirty && !resident_pages(cache)[0].writeback
	cache.sync(voidptr(d), store) or { panic('second sync failed') }
	assert d.bytes == []u8{len: 4096, init: 0x22}
	assert !resident_pages(cache)[0].dirty
	d.cache = unsafe { nil }
	cache.release(voidptr(d), store) or { panic('release failed') }
}

fn crowd_the_cache(mut d Device) {
	mut cache := unsafe { d.cache }
	// A miss with the only resident page in flight goes over capacity rather
	// than replacing it; neither advice nor memory pressure may drop it.
	assert read_bytes(mut cache, d, 4096, 1) == d.bytes[4096..4097]
	assert cache.resident == 2
	cache.discard(0, u64(d.bytes.len))
	assert cache.resident == 1 && resident_pages(cache)[0].index == 0
	assert read_bytes(mut cache, d, 4096, 1) == d.bytes[4096..4097]
	assert cache.reclaim_clean(8) == 1
	assert cache.resident == 1 && resident_pages(cache)[0].index == 0
	assert resident_pages(cache)[0].writeback
	mut failed := false
	cache.release(voidptr(d), store) or { failed = true }
	assert failed && cache.resident == 1
}

fn test_a_page_in_flight_stays_resident() {
	mut d := device(2 * 4096)
	mut cache := Cache{capacity: 1}
	d.cache = &cache
	write_bytes(mut cache, d, 0, []u8{len: 4096, init: 0x33})
	d.during_write = crowd_the_cache
	cache.sync(voidptr(d), store) or { panic('sync failed') }
	assert d.bytes[..4096] == []u8{len: 4096, init: 0x33}
	assert cache.resident == 1 && !resident_pages(cache)[0].writeback
	// Once it has landed the page is an ordinary clean one again.
	assert read_bytes(mut cache, d, 4096, 1) == d.bytes[4096..4097]
	assert cache.resident == 1 && resident_pages(cache)[0].index == 1
	d.cache = unsafe { nil }
	cache.release(voidptr(d), store) or { panic('release failed') }
}

struct Finished {
mut:
	syncs [2]bool
}

fn sync_in_thread(cache_address voidptr, d &Device, mut finished Finished, which int) {
	mut cache := unsafe { &Cache(cache_address) }
	cache.sync(voidptr(d), store) or { panic('background sync failed') }
	finished.syncs[which] = true
}

// fsync must not return while the page it covers is still on its way to the
// device, even though another sync took the page and it looks clean; and a
// newer copy must not be written until the older one has landed.
fn test_sync_waits_for_a_page_another_sync_is_writing() {
	for redirty in [false, true] {
		mut d := device(4096)
		d.entered = chan bool{}
		d.proceed = chan bool{}
		mut cache := Cache{capacity: 2}
		write_bytes(mut cache, d, 0, []u8{len: 4096, init: 0x44})
		d.hold_next = true
		mut finished := &Finished{}
		first := spawn sync_in_thread(voidptr(&cache), d, mut finished, 0)
		_ := <-d.entered
		assert resident_pages(cache)[0].writeback
		if redirty {
			write_bytes(mut cache, d, 0, []u8{len: 4096, init: 0x55})
		}
		second := spawn sync_in_thread(voidptr(&cache), d, mut finished, 1)
		time.sleep(50 * time.millisecond)
		assert !finished.syncs[1]
		assert d.writes == 1
		d.proceed <- true
		first.wait()
		second.wait()
		assert finished.syncs[0] && finished.syncs[1]
		if redirty {
			assert d.writes == 2
			assert d.bytes == []u8{len: 4096, init: 0x55}
		} else {
			assert d.writes == 1
			assert d.bytes == []u8{len: 4096, init: 0x44}
		}
		assert !resident_pages(cache)[0].dirty && !resident_pages(cache)[0].writeback
		cache.release(voidptr(d), store) or { panic('release failed') }
	}
}

// Past the dirty limit a writer is told to flush, which EXT2 does on its way
// back to userspace with nothing held; the cache itself writes nothing yet.
fn test_the_dirty_limit_asks_for_a_flush() {
	pages := dirty_limit + 8
	mut d := device(pages * 4096)
	mut cache := Cache{capacity: pages}
	for page in 0 .. dirty_limit {
		write_bytes(mut cache, d, page * 4096, []u8{len: 4096, init: 1})
	}
	assert !cache.over_dirty_limit()
	write_bytes(mut cache, d, dirty_limit * 4096, []u8{len: 4096, init: 1})
	assert cache.over_dirty_limit()
	assert d.writes == 0
	cache.sync(voidptr(d), store) or { panic('sync failed') }
	assert !cache.over_dirty_limit() && cache.dirty_pages == 0
	assert d.writes == (dirty_limit + 1 + int(max_run_pages) - 1) / int(max_run_pages)
	cache.release(voidptr(d), store) or { panic('release failed') }
}

// Past the ceiling a write puts the oldest dirty pages on the device itself,
// holding the lock: nothing else bounds a single enormous write.
fn test_writes_past_the_dirty_ceiling_write_the_oldest_back() {
	pages := dirty_ceiling + 8
	run := int(max_run_pages)
	mut d := device(pages * 4096)
	mut cache := Cache{capacity: pages}
	for page in 0 .. pages {
		write_bytes(mut cache, d, page * 4096, []u8{len: 4096, init: u8(page % 200 + 1)})
	}
	// Crossing the ceiling sent the oldest run in one request.
	assert d.writes == 1
	assert cache.dirty_pages == pages - run
	assert dirty_list_matches(cache)
	for page in 0 .. run {
		assert d.bytes[page * 4096..(page + 1) * 4096] == []u8{len: 4096, init: u8(page % 200 + 1)}
	}
	assert d.bytes[run * 4096] == u8((run * 4096) % 251)
	assert !resident_pages(cache)[run - 1].dirty && resident_pages(cache)[run].dirty
	// Rewriting an old page puts it at the back of the line.
	write_bytes(mut cache, d, 0, []u8{len: 4096, init: 0xee})
	assert d.writes == 1
	assert cache.dirty_last.index == 0
	cache.sync(voidptr(d), store) or { panic('sync failed') }
	assert cache.dirty_pages == 0 && dirty_list_matches(cache)
	assert d.writes == 1 + (pages - run + run - 1) / run + 1
	assert d.bytes[..4096] == []u8{len: 4096, init: 0xee}
	for page in 1 .. pages {
		assert d.bytes[page * 4096] == u8(page % 200 + 1)
	}
	cache.release(voidptr(d), store) or { panic('release failed') }
}

// blocks.v: with pages larger than a block, blocks share pages, come zeroed,
// and a page goes back only with the last of its blocks, in whatever order
// they are freed.
fn test_blocks_share_pages_and_give_them_back() {
	blocks := int(page_size / page_bytes)
	if blocks == 1 {
		return
	}
	println('blocks.v: ${blocks} blocks to a ${page_size}-byte page')
	before := memory.live_pmm
	mut held := []&u8{}
	for _ in 0 .. 2 * blocks + 1 {
		block := alloc_block()
		assert block != unsafe { nil }
		for i in 0 .. int(page_bytes) {
			assert unsafe { block[i] } == 0
		}
		unsafe { C.memset(block, 0x5a, page_bytes) }
		held << block
	}
	assert memory.live_pmm == before + 3
	for i, a in held {
		for j, b in held {
			if i != j {
				assert voidptr(a) != voidptr(b)
			}
		}
	}
	// Every other block first: no page is empty until the second pass.
	for i := 0; i < held.len; i += 2 {
		free_block(held[i])
	}
	assert memory.live_pmm == before + 2
	reused := alloc_block()
	assert unsafe { reused[0] } == 0
	assert memory.live_pmm == before + 2
	free_block(reused)
	for i := 1; i < held.len; i += 2 {
		free_block(held[i])
	}
	assert memory.live_pmm == before
	assert free_blocks == unsafe { nil }
	unsafe { held.free() }
}

fn read_through_bytes(mut cache Cache, d &Device, loc int, count int) []u8 {
	mut out := []u8{len: count}
	got := cache.read_through(voidptr(d), load, store, unsafe { voidptr(&out[0]) }, u64(loc),
		u64(count), u64(d.bytes.len)) or { panic('unexpected read_through failure') }
	assert got == count
	return out
}

// read_through(): what the caller keeps is not kept again. Blocks the cache
// does not hold are read from the device in runs and not put in it; one it
// holds, written and not yet on the device, is read from the cache; a block
// only partly asked for goes through the cache.
fn test_read_through_keeps_no_copy_and_sees_unwritten_data() {
	mut d := device(16 * 4096)
	mut cache := Cache{capacity: 32}
	defer { cache.release(voidptr(d), store) or { panic('release failed') } }
	got := read_through_bytes(mut cache, d, 0, 8 * 4096)
	assert got == d.bytes[..8 * 4096]
	assert cache.resident == 0
	assert d.reads == 1
	// Changed in the cache, not on the device: read_through sees the change.
	write_bytes(mut cache, d, 4096 + 10, [u8(1), 2, 3])
	assert cache.dirty_pages == 1
	before := d.reads
	again := read_through_bytes(mut cache, d, 0, 4 * 4096)
	assert again[4096 + 10..4096 + 13] == [u8(1), 2, 3]
	assert again[..4096] == d.bytes[..4096]
	assert again[2 * 4096..4 * 4096] == d.bytes[2 * 4096..4 * 4096]
	// Block 0 alone, then the run of blocks 2 and 3 around the cached block 1.
	assert d.reads == before + 2
	assert cache.resident == 1
	// A partial block is read through the cache as read() reads it.
	partial := read_through_bytes(mut cache, d, 9 * 4096 + 100, 200)
	assert partial == d.bytes[9 * 4096 + 100..9 * 4096 + 300]
	assert cache.resident == 2
}

fn test_read_through_failure_keeps_nothing() {
	mut d := device(8 * 4096)
	mut cache := Cache{capacity: 8}
	defer { cache.release(voidptr(d), store) or { panic('release failed') } }
	// A device that fails the first run: nothing read, nothing kept beyond
	// the block already cached.
	_ = read_bytes(mut cache, d, 4096, 4096)
	mut out := []u8{len: 4 * 4096}
	d.fail_read = true
	got := cache.read_through(voidptr(d), load, store, unsafe { voidptr(&out[0]) }, 0,
		u64(out.len), u64(d.bytes.len)) or { -1 }
	assert got == -1
	d.fail_read = false
	assert cache.resident == 1
}

fn reclaim_test_flush(_context voidptr) ? {}

// reclaim_caches() answers in physical pages actually given back. With four
// blocks to a page, a page goes back only with its last block: a dirty block
// keeps its page, however many of the others are taken.
fn test_reclaim_counts_pages_given_back() {
	blocks := int(page_size / page_bytes)
	mut d := device(16 * 4096)
	mut cache := &Cache{capacity: 32}
	assert register_cache(cache, voidptr(d), store, reclaim_test_flush)
	before := memory.live_pmm
	_ = read_bytes(mut cache, d, 0, 8 * 4096)
	assert memory.live_pmm == before + 8 / blocks
	write_bytes(mut cache, d, 10, [u8(7)])
	assert reclaim_caches(1) == 1
	assert memory.live_pmm == before + 8 / blocks - 1
	if blocks > 1 {
		// What is left is the dirty block's page: nothing more comes back.
		assert reclaim_caches(1) == 0
		assert memory.live_pmm == before + 1
	} else {
		assert reclaim_caches(1) == 1
	}
	registered_caches_len = 0
	cache.release(voidptr(d), store) or { panic('release failed') }
	assert memory.live_pmm == before
	unsafe { free(cache) }
}
