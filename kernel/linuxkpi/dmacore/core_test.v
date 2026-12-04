// SPDX-License-Identifier: GPL-2.0-only
module dmacore

const cell_size = 128

struct Cell {
mut:
	live bool
	data [cell_size]u8
}

struct Fake {
mut:
	cells [max_mappings]Cell
	locked bool
	allocations int
	releases int
	live int
	reads int
	writes int
	copies int
	fail_allocation int
	high_bus bool
	close_in_allocate bool
	close_in_copy bool
	reenter_mapping bool
	reenter_bus u64
	context &Context = unsafe { nil }
	generation u64 = 1
}

fn fake_lock(opaque voidptr) u64 {
	mut fake := unsafe { &Fake(opaque) }
	assert !fake.locked
	fake.locked = true
	return 0xfeed
}

fn fake_unlock(opaque voidptr, flags u64) {
	mut fake := unsafe { &Fake(opaque) }
	assert fake.locked
	assert flags == 0xfeed
	fake.locked = false
}

fn fake_allocate(opaque voidptr, bytes u64) ?Allocation {
	mut fake := unsafe { &Fake(opaque) }
	assert !fake.locked
	fake.allocations++
	if fake.close_in_allocate {
		fake.close_in_allocate = false
		assert fake.context.begin_close(fake.generation) == 0
		assert fake.context.finish_close(fake.generation, true) == error_busy
	}
	if fake.allocations == fake.fail_allocation || bytes > cell_size { return none }
	for index in 0 .. max_mappings {
		if fake.cells[index].live { continue }
		fake.cells[index].live = true
		for byte in 0 .. cell_size { fake.cells[index].data[byte] = 0xa5 }
		fake.live++
		return Allocation{
			cpu: unsafe { voidptr(&fake.cells[index].data[0]) }
			bus: u64(index + 1) * 4096 + if fake.high_bus { u64(1) << 32 } else { u64(0) }
			bytes: cell_size
			cookie: unsafe { voidptr(index + 1) }
		}
	}
	return none
}

fn fake_release(opaque voidptr, allocation Allocation) {
	mut fake := unsafe { &Fake(opaque) }
	assert !fake.locked
	index := int(allocation.cookie) - 1
	assert index >= 0 && index < max_mappings
	assert fake.cells[index].live
	assert allocation.cpu == unsafe { voidptr(&fake.cells[index].data[0]) }
	fake.cells[index].live = false
	fake.releases++
	fake.live--
}

fn fake_copy(opaque voidptr, destination voidptr, source voidptr, bytes u64) {
	mut fake := unsafe { &Fake(opaque) }
	assert !fake.locked
	if fake.close_in_copy {
		fake.close_in_copy = false
		assert fake.context.begin_close(fake.generation) == 0
		assert fake.context.finish_close(fake.generation, true) == error_busy
	}
	if fake.reenter_mapping {
		fake.reenter_mapping = false
		assert fake.context.unmap(fake.generation, fake.reenter_bus, 8, .from_device) == error_busy
		assert fake.context.sync_for_cpu(fake.generation, fake.reenter_bus, 8, .from_device) == error_busy
	}
	fake.copies++
	unsafe {
		mut dst := &u8(destination)
		src := &u8(source)
		for index := u64(0); index < bytes; index++ { dst[index] = src[index] }
	}
}

fn fake_zero(opaque voidptr, destination voidptr, bytes u64) {
	fake := unsafe { &Fake(opaque) }
	assert !fake.locked
	unsafe {
		mut dst := &u8(destination)
		for index := u64(0); index < bytes; index++ { dst[index] = 0 }
	}
}

fn fake_read_barrier(opaque voidptr) {
	mut fake := unsafe { &Fake(opaque) }
	assert !fake.locked
	fake.reads++
}

fn fake_write_barrier(opaque voidptr) {
	mut fake := unsafe { &Fake(opaque) }
	assert !fake.locked
	fake.writes++
}

fn backend(fake &Fake) Backend {
	return Backend{
		context: unsafe { voidptr(fake) }
		allocate: fake_allocate
		release: fake_release
		copy: fake_copy
		zero: fake_zero
		read_barrier: fake_read_barrier
		write_barrier: fake_write_barrier
		lock: fake_lock
		unlock: fake_unlock
	}
}

fn test_all_streaming_directions_and_partial_synchronization() {
	for direction in [Direction.to_device, .from_device, .bidirectional]! {
		mut fake := &Fake{}
		mut ctx := &Context{}
		assert ctx.open(backend(fake), 1)
		mut original := [16]u8{init: 0x11}
		bus, status := ctx.map(1, unsafe { &original[0] }, 16, direction)
		assert status == 0
		assert bus == 4096
		assert fake.live == 1
		for byte in 0 .. 16 {
			assert fake.cells[0].data[byte] == if direction == .from_device { u8(0) } else { u8(0x11) }
		}
		assert fake.writes == 1
		for byte in 0 .. 16 { fake.cells[0].data[byte] = 0x22 }
		assert ctx.sync_for_cpu(1, bus + 4, 4, direction) == 0
		for byte in 0 .. 16 {
			assert original[byte] == if direction != .to_device && byte >= 4 && byte < 8 { u8(0x22) } else { u8(0x11) }
		}
		original[6] = 0x33
		assert ctx.sync_for_device(1, bus + 6, 1, direction) == 0
		assert fake.cells[0].data[6] == if direction == .from_device { u8(0x22) } else { u8(0x33) }
		assert ctx.unmap(1, bus, 16, direction) == 0
		assert fake.live == 0
		assert fake.releases == 1
		assert fake.reads == 2
		assert fake.writes == 2
		assert ctx.unmap(1, bus, 16, direction) == error_invalid
		assert fake.releases == 1
		assert ctx.begin_close(1) == 0
		assert ctx.finish_close(1, true) == 0
	}
}

fn test_same_original_page_has_independent_dma_ownership() {
	mut fake := &Fake{}
	mut ctx := &Context{}
	assert ctx.open(backend(fake), 1)
	mut original := [32]u8{init: 0x42}
	first, first_status := ctx.map(1, unsafe { &original[0] }, 8, .from_device)
	second, second_status := ctx.map(1, unsafe { &original[8] }, 16, .from_device)
	assert first_status == 0 && second_status == 0
	assert first != second
	fake.cells[0].data[0] = 0x66
	fake.cells[1].data[0] = 0x77
	assert ctx.unmap(1, first, 8, .from_device) == 0
	assert original[0] == 0x66 && original[8] == 0x42
	assert fake.cells[1].live
	assert ctx.sync_for_cpu(1, second, 16, .from_device) == 0
	assert original[8] == 0x77
	assert ctx.unmap(1, second, 16, .from_device) == 0
	assert fake.live == 0
}

fn test_mismatched_ranges_directions_generations_and_kinds_never_free() {
	mut fake := &Fake{}
	mut ctx := &Context{}
	assert ctx.open(backend(fake), 7)
	mut original := [16]u8{}
	bus, status := ctx.map(7, unsafe { &original[0] }, 16, .from_device)
	assert status == 0
	assert ctx.unmap(8, bus, 16, .from_device) == error_shutdown
	assert ctx.unmap(7, bus, 16, .to_device) == error_invalid
	assert ctx.unmap(7, bus, 15, .from_device) == error_invalid
	assert ctx.unmap(7, bus + 1, 15, .from_device) == error_invalid
	assert ctx.sync_for_cpu(7, bus + 15, 2, .from_device) == error_invalid
	assert ctx.sync_for_device(7, mapping_error - 1, 4, .from_device) == error_invalid
	assert ctx.sync_for_cpu(7, bus, 0, .from_device) == error_invalid
	assert ctx.free_coherent(7, Buffer{unsafe { &original[0] }, bus, 16}) == error_invalid
	assert fake.releases == 0
	assert ctx.snapshot().mappings == 1
	assert ctx.unmap(7, bus, 16, .from_device) == 0
}

fn test_coherent_zeroing_and_exact_free() {
	mut fake := &Fake{}
	mut ctx := &Context{}
	assert ctx.open(backend(fake), 1)
	buffer, status := ctx.alloc_coherent(1, 32)
	assert status == 0
	assert buffer.bus == 4096
	for byte in 0 .. 32 { assert fake.cells[0].data[byte] == 0 }
	assert fake.cells[0].data[32] == 0xa5
	assert ctx.free_coherent(1, Buffer{buffer.cpu, buffer.bus, 31}) == error_invalid
	assert ctx.free_coherent(1, Buffer{unsafe { nil }, buffer.bus, 32}) == error_invalid
	assert ctx.unmap(1, buffer.bus, 32, .bidirectional) == error_invalid
	assert ctx.sync_for_cpu(1, buffer.bus, 32, .bidirectional) == error_invalid
	assert fake.releases == 0
	assert ctx.free_coherent(1, buffer) == 0
	assert ctx.free_coherent(1, buffer) == error_invalid
	assert fake.releases == 1
}

fn test_allocation_failure_and_mask_rejection_leave_no_mapping() {
	mut fake := &Fake{fail_allocation: 1}
	mut ctx := &Context{}
	assert !ctx.open(Backend{}, 1)
	assert ctx.open(backend(fake), 1)
	mut original := [8]u8{}
	first, first_status := ctx.map(1, unsafe { &original[0] }, 8, .to_device)
	assert first_status == error_memory && first == mapping_error
	assert ctx.snapshot().operations == 0 && ctx.snapshot().mappings == 0
	assert fake.releases == 0
	assert !ctx.set_masks(1, 0, 0xffffffff)
	assert !ctx.set_masks(1, 0xffff0000, 0xffffffff)
	assert ctx.set_masks(1, 0xffffffff, 0xffffffff)
	fake.high_bus = true
	bus, status := ctx.map(1, unsafe { &original[0] }, 8, .to_device)
	assert status == error_memory && bus == mapping_error
	assert fake.releases == 1 && fake.live == 0
	assert ctx.snapshot().operations == 0 && ctx.snapshot().mappings == 0
	fake.high_bus = false
	valid, valid_status := ctx.map(1, unsafe { &original[0] }, 8, .to_device)
	assert valid_status == 0
	assert !ctx.set_masks(1, ~u64(0), ~u64(0))
	assert ctx.unmap(1, valid, 8, .to_device) == 0
	invalid, invalid_status := ctx.map(1, unsafe { nil }, 8, .to_device)
	assert invalid_status == error_invalid && invalid == mapping_error
	too_big, too_big_status := ctx.alloc_coherent(1, max_transfer + 1)
	assert too_big_status == error_invalid && too_big.bus == mapping_error
	assert fake.live == 0
}

fn test_shutdown_during_allocation_never_publishes_dma_address() {
	mut fake := &Fake{}
	mut ctx := &Context{}
	fake.context = ctx
	fake.close_in_allocate = true
	assert ctx.open(backend(fake), 1)
	mut original := [8]u8{}
	bus, status := ctx.map(1, unsafe { &original[0] }, 8, .to_device)
	assert status == error_shutdown && bus == mapping_error
	assert fake.live == 0 && fake.releases == 1
	assert ctx.snapshot().mappings == 0 && ctx.snapshot().operations == 0
	assert ctx.finish_close(1, true) == 0
	assert ctx.snapshot().state == .closed
}

fn test_shutdown_waits_for_sync_and_does_not_copy_cancelled_buffers() {
	mut fake := &Fake{}
	mut ctx := &Context{}
	fake.context = ctx
	assert ctx.open(backend(fake), 1)
	mut original := [8]u8{}
	bus, status := ctx.map(1, unsafe { &original[0] }, 8, .from_device)
	assert status == 0
	fake.cells[0].data[0] = 0x55
	fake.close_in_copy = true
	assert ctx.sync_for_cpu(1, bus, 8, .from_device) == 0
	assert original[0] == 0x55
	assert ctx.snapshot().state == .closing && ctx.snapshot().operations == 0
	fake.cells[0].data[0] = 0x99
	assert ctx.finish_close(1, true) == 0
	assert original[0] == 0x55
	assert fake.live == 0
}

fn test_failed_stop_quarantines_until_hardware_isolated() {
	mut fake := &Fake{}
	mut ctx := &Context{}
	assert ctx.open(backend(fake), 1)
	mut original := [8]u8{}
	bus, status := ctx.map(1, unsafe { &original[0] }, 8, .from_device)
	assert status == 0
	assert ctx.finish_close(1, true) == error_invalid
	assert ctx.begin_close(1) == 0
	assert ctx.finish_close(1, false) == error_busy
	assert ctx.snapshot().state == .quarantined
	assert fake.live == 1 && fake.releases == 0
	assert ctx.unmap(1, bus, 8, .from_device) == error_shutdown
	assert !ctx.open(backend(fake), 2)
	refused, refused_status := ctx.alloc_coherent(1, 8)
	assert refused_status == error_shutdown && refused.bus == mapping_error
	assert ctx.finish_close(1, true) == 0
	assert fake.live == 0 && fake.releases == 1
	assert ctx.finish_close(1, true) == 0
	assert !ctx.open(backend(fake), 1)
	assert ctx.open(backend(fake), 2)
	new_bus, new_status := ctx.map(2, unsafe { &original[0] }, 8, .from_device)
	assert new_status == 0 && new_bus == bus
	assert ctx.unmap(1, bus, 8, .from_device) == error_shutdown
	assert fake.live == 1
	assert ctx.unmap(2, new_bus, 8, .from_device) == 0
}

fn test_capacity_failure_and_repeated_lifetimes_remain_bounded() {
	mut fake := &Fake{}
	mut ctx := &Context{}
	assert ctx.open(backend(fake), 1)
	mut original := [8]u8{}
	for _ in 0 .. max_mappings {
		_, status := ctx.map(1, unsafe { &original[0] }, 8, .to_device)
		assert status == 0
	}
	bus, status := ctx.map(1, unsafe { &original[0] }, 8, .to_device)
	assert status == error_memory && bus == mapping_error
	assert fake.live == max_mappings
	assert ctx.begin_close(1) == 0
	assert ctx.finish_close(1, true) == 0
	assert fake.live == 0
	for generation := u64(2); generation < 102; generation++ {
		assert ctx.open(backend(fake), generation)
		buffer, allocated := ctx.alloc_coherent(generation, 8)
		assert allocated == 0
		assert ctx.free_coherent(generation, buffer) == 0
		assert ctx.begin_close(generation) == 0
		assert ctx.finish_close(generation, true) == 0
		assert fake.live == 0
		assert ctx.snapshot().mappings == 0 && ctx.snapshot().operations == 0
	}
	assert fake.allocations == fake.releases
}

fn test_mapping_cannot_be_unmapped_or_synchronized_inside_active_copy() {
	mut fake := &Fake{}
	mut ctx := &Context{}
	fake.context = ctx
	assert ctx.open(backend(fake), 1)
	mut original := [8]u8{}
	bus, status := ctx.map(1, unsafe { &original[0] }, 8, .from_device)
	assert status == 0
	fake.reenter_bus = bus
	fake.reenter_mapping = true
	fake.cells[0].data[0] = 0x87
	assert ctx.sync_for_cpu(1, bus, 8, .from_device) == 0
	assert original[0] == 0x87 && fake.releases == 0 && fake.live == 1
	assert ctx.snapshot().operations == 0
	assert ctx.unmap(1, bus, 8, .from_device) == 0
	assert fake.releases == 1 && fake.live == 0
}
