// SPDX-License-Identifier: GPL-2.0-only
// Owned DMA buffers for Linux driver bindings.
//
// Streaming buffers use a private native DMA allocation. Linux kmalloc/skb
// objects may share physical pages; exposing their original pages would give
// the device access to unrelated allocations.
//
// A context belongs to one device binding. Its generation is checked on every
// operation. The backend must provide an IRQ-safe lock and unique, zeroable
// DMA allocations. Allocation, copying, barriers and freeing run outside that
// lock. A failed shutdown retains DMA storage until the caller establishes
// that hardware is stopped or isolated.
module dmacore

pub const mapping_error = ~u64(0)
pub const max_mappings = 1024
pub const max_transfer = u64(16 * 1024 * 1024)
pub const error_invalid = i32(-22)
pub const error_busy = i32(-16)
pub const error_memory = i32(-12)
pub const error_shutdown = i32(-108)

pub enum Direction {
	bidirectional
	to_device
	from_device
}

pub enum State {
	idle
	live
	closing
	quarantined
	draining
	closed
}

enum Kind {
	streaming
	coherent
}

enum Slot {
	empty
	reserved
	ready
	busy
}

pub struct Allocation {
pub:
	cpu voidptr
	bus u64
	bytes u64
	cookie voidptr
}

pub type Allocate = fn (context voidptr, bytes u64) ?Allocation
pub type Release = fn (context voidptr, allocation Allocation)
pub type Copy = fn (context voidptr, destination voidptr, source voidptr, bytes u64)
pub type Zero = fn (context voidptr, destination voidptr, bytes u64)
pub type Barrier = fn (context voidptr)
pub type Lock = fn (context voidptr) u64
pub type Unlock = fn (context voidptr, flags u64)

pub struct Backend {
pub:
	context voidptr
	allocate Allocate = unsafe { nil }
	release Release = unsafe { nil }
	copy Copy = unsafe { nil }
	zero Zero = unsafe { nil }
	read_barrier Barrier = unsafe { nil }
	write_barrier Barrier = unsafe { nil }
	lock Lock = unsafe { nil }
	unlock Unlock = unsafe { nil }
}

pub struct Buffer {
pub:
	cpu voidptr
	bus u64 = mapping_error
	bytes u64
}

struct Record {
mut:
	slot Slot
	kind Kind
	original voidptr
	bytes u64
	direction Direction
	allocation Allocation
}

pub struct Snapshot {
pub:
	state State
	generation u64
	mappings u32
	operations u32
}

pub struct Context {
mut:
	backend Backend
	generation u64
	state State
	stream_mask u64 = ~u64(0)
	coherent_mask u64 = ~u64(0)
	operations u32
	count u32
	records [max_mappings]Record
}

fn valid_backend(backend Backend) bool {
	return backend.allocate != unsafe { nil } && backend.release != unsafe { nil }
		&& backend.copy != unsafe { nil } && backend.zero != unsafe { nil }
		&& backend.read_barrier != unsafe { nil } && backend.write_barrier != unsafe { nil }
		&& backend.lock != unsafe { nil } && backend.unlock != unsafe { nil }
}

// The binding owner serializes open() against all use of this context.
// Generations never repeat, including after a failed or empty binding.
pub fn (mut ctx Context) open(backend Backend, generation u64) bool {
	if !valid_backend(backend) || generation == 0 || generation <= ctx.generation
		|| (ctx.state != .idle && ctx.state != .closed) || ctx.count != 0 || ctx.operations != 0 {
		return false
	}
	ctx.backend = backend
	ctx.generation = generation
	ctx.stream_mask = ~u64(0)
	ctx.coherent_mask = ~u64(0)
	ctx.state = .live
	return true
}

pub fn (mut ctx Context) snapshot() Snapshot {
	if ctx.backend.lock == unsafe { nil } { return Snapshot{} }
	flags := ctx.backend.lock(ctx.backend.context)
	result := Snapshot{ctx.state, ctx.generation, ctx.count, ctx.operations}
	ctx.backend.unlock(ctx.backend.context, flags)
	return result
}

fn valid_mask(mask u64) bool {
	// A DMA mask is a contiguous set of low address bits.
	return mask != 0 && (mask == ~u64(0) || mask & (mask + 1) == 0)
}

// Masks may be changed only while there are no owned or in-progress buffers.
// The backend may impose a stricter hardware/domain limit as well.
pub fn (mut ctx Context) set_masks(generation u64, streaming u64, coherent u64) bool {
	if ctx.backend.lock == unsafe { nil } || !valid_mask(streaming) || !valid_mask(coherent) { return false }
	flags := ctx.backend.lock(ctx.backend.context)
	defer { ctx.backend.unlock(ctx.backend.context, flags) }
	if ctx.generation != generation || ctx.state != .live || ctx.count != 0 || ctx.operations != 0 {
		return false
	}
	ctx.stream_mask = streaming
	ctx.coherent_mask = coherent
	return true
}

fn valid_range(address u64, bytes u64) bool {
	return bytes != 0 && bytes <= max_transfer && address <= ~u64(0) - (bytes - 1)
}

fn (mut ctx Context) reserve(generation u64, kind Kind, original voidptr, bytes u64,
	direction Direction) (int, u64, i32) {
	if ctx.backend.lock == unsafe { nil } { return -1, 0, error_shutdown }
	flags := ctx.backend.lock(ctx.backend.context)
	defer { ctx.backend.unlock(ctx.backend.context, flags) }
	if ctx.generation != generation || ctx.state != .live {
		return -1, 0, error_shutdown
	}
	for index in 0 .. max_mappings {
		if ctx.records[index].slot == .empty {
			ctx.records[index] = Record{
				slot: .reserved
				kind: kind
				original: original
				bytes: bytes
				direction: direction
			}
			ctx.operations++
			return index, if kind == .coherent { ctx.coherent_mask } else { ctx.stream_mask }, 0
		}
	}
	return -1, 0, error_memory
}

fn (mut ctx Context) abandon(index int) {
	flags := ctx.backend.lock(ctx.backend.context)
	ctx.records[index] = Record{}
	ctx.operations--
	ctx.backend.unlock(ctx.backend.context, flags)
}

fn (mut ctx Context) allocate(generation u64, original voidptr, bytes u64,
	direction Direction, kind Kind) (Buffer, i32) {
	if direction !in [.bidirectional, .to_device, .from_device] || !valid_range(0, bytes) || (kind == .streaming && (original == unsafe { nil }
		|| !valid_range(u64(original), bytes))) {
		return Buffer{}, error_invalid
	}
	index, mask, status := ctx.reserve(generation, kind, original, bytes, direction)
	if status != 0 { return Buffer{}, status }
	allocation := ctx.backend.allocate(ctx.backend.context, bytes) or {
		ctx.abandon(index)
		return Buffer{}, error_memory
	}
	if allocation.cpu == unsafe { nil } || allocation.bytes < bytes
		|| !valid_range(u64(allocation.cpu), bytes) || !valid_range(allocation.bus, bytes)
		|| allocation.bus == mapping_error || allocation.bus > mask || bytes - 1 > mask - allocation.bus {
		ctx.backend.release(ctx.backend.context, allocation)
		ctx.abandon(index)
		return Buffer{}, error_memory
	}
	// Clear FROM_DEVICE and coherent storage too. A short device write must
	// not copy stale allocator contents back into a packet buffer.
	ctx.backend.zero(ctx.backend.context, allocation.cpu, bytes)
	if kind == .streaming && direction != .from_device {
		ctx.backend.copy(ctx.backend.context, allocation.cpu, original, bytes)
	}
	ctx.backend.write_barrier(ctx.backend.context)
	flags := ctx.backend.lock(ctx.backend.context)
	if ctx.generation != generation || ctx.state != .live {
		ctx.backend.unlock(ctx.backend.context, flags)
		// This address was never published to the driver/device.
		ctx.backend.release(ctx.backend.context, allocation)
		ctx.abandon(index)
		return Buffer{}, error_shutdown
	}
	ctx.records[index].allocation = allocation
	ctx.records[index].slot = .ready
	ctx.count++
	ctx.operations--
	ctx.backend.unlock(ctx.backend.context, flags)
	return Buffer{allocation.cpu, allocation.bus, bytes}, 0
}

pub fn (mut ctx Context) map(generation u64, original voidptr, bytes u64,
	direction Direction) (u64, i32) {
	buffer, status := ctx.allocate(generation, original, bytes, direction, .streaming)
	return buffer.bus, status
}

pub fn (mut ctx Context) alloc_coherent(generation u64, bytes u64) (Buffer, i32) {
	return ctx.allocate(generation, unsafe { nil }, bytes, .bidirectional, .coherent)
}

// Claim a mapping without holding the lock across a copy or native free.
// Operations on different mappings may proceed concurrently. Overlapping
// operations on the same mapping fail instead of racing its lifetime.
fn (mut ctx Context) claim(generation u64, bus u64, bytes u64, direction Direction,
	kind Kind, exact bool, cpu voidptr) (int, Record, u64, i32) {
	if ctx.backend.lock == unsafe { nil } || !valid_range(bus, bytes) { return -1, Record{}, 0, error_invalid }
	flags := ctx.backend.lock(ctx.backend.context)
	defer { ctx.backend.unlock(ctx.backend.context, flags) }
	if ctx.generation != generation || (ctx.state != .live && ctx.state != .closing) {
		return -1, Record{}, 0, error_shutdown
	}
	for index in 0 .. max_mappings {
		record := ctx.records[index]
		if record.slot == .empty || record.slot == .reserved || record.kind != kind
			|| record.direction != direction || bus < record.allocation.bus {
			continue
		}
		offset := bus - record.allocation.bus
		if offset > record.bytes || bytes > record.bytes - offset { continue }
		if exact && (offset != 0 || bytes != record.bytes
			|| (kind == .coherent && cpu != record.allocation.cpu)) {
			return -1, Record{}, 0, error_invalid
		}
		if record.slot != .ready { return -1, Record{}, 0, error_busy }
		ctx.records[index].slot = .busy
		ctx.operations++
		return index, record, offset, 0
	}
	return -1, Record{}, 0, error_invalid
}

fn pointer_at(pointer voidptr, offset u64) voidptr {
	return unsafe { voidptr(u64(pointer) + offset) }
}

fn (mut ctx Context) finish(index int, remove bool) {
	flags := ctx.backend.lock(ctx.backend.context)
	if remove {
		ctx.records[index] = Record{}
		ctx.count--
	} else {
		ctx.records[index].slot = .ready
	}
	ctx.operations--
	ctx.backend.unlock(ctx.backend.context, flags)
}

pub fn (mut ctx Context) sync_for_cpu(generation u64, bus u64, bytes u64,
	direction Direction) i32 {
	index, record, offset, status := ctx.claim(generation, bus, bytes, direction, .streaming,
		false, unsafe { nil })
	if status != 0 { return status }
	ctx.backend.read_barrier(ctx.backend.context)
	if direction != .to_device {
		ctx.backend.copy(ctx.backend.context, pointer_at(record.original, offset),
			pointer_at(record.allocation.cpu, offset), bytes)
	}
	ctx.finish(index, false)
	return 0
}

pub fn (mut ctx Context) sync_for_device(generation u64, bus u64, bytes u64,
	direction Direction) i32 {
	index, record, offset, status := ctx.claim(generation, bus, bytes, direction, .streaming,
		false, unsafe { nil })
	if status != 0 { return status }
	if direction != .from_device {
		ctx.backend.copy(ctx.backend.context, pointer_at(record.allocation.cpu, offset),
			pointer_at(record.original, offset), bytes)
	}
	ctx.backend.write_barrier(ctx.backend.context)
	ctx.finish(index, false)
	return 0
}

pub fn (mut ctx Context) unmap(generation u64, bus u64, bytes u64,
	direction Direction) i32 {
	index, record, _, status := ctx.claim(generation, bus, bytes, direction, .streaming,
		true, unsafe { nil })
	if status != 0 { return status }
	ctx.backend.read_barrier(ctx.backend.context)
	if direction != .to_device {
		ctx.backend.copy(ctx.backend.context, record.original, record.allocation.cpu, bytes)
	}
	ctx.backend.release(ctx.backend.context, record.allocation)
	ctx.finish(index, true)
	return 0
}

pub fn (mut ctx Context) free_coherent(generation u64, buffer Buffer) i32 {
	index, record, _, status := ctx.claim(generation, buffer.bus, buffer.bytes, .bidirectional,
		.coherent, true, buffer.cpu)
	if status != 0 { return status }
	ctx.backend.release(ctx.backend.context, record.allocation)
	ctx.finish(index, true)
	return 0
}

// Stop admitting new mappings before the driver stops its queues, IRQs and
// hardware. Existing sync/unmap/free calls remain available for that teardown.
pub fn (mut ctx Context) begin_close(generation u64) i32 {
	if ctx.backend.lock == unsafe { nil } { return error_shutdown }
	flags := ctx.backend.lock(ctx.backend.context)
	defer { ctx.backend.unlock(ctx.backend.context, flags) }
	if ctx.generation != generation { return error_shutdown }
	if ctx.state == .closing || ctx.state == .quarantined || ctx.state == .closed { return 0 }
	if ctx.state != .live { return error_busy }
	ctx.state = .closing
	return 0
}

// The binding owner calls this only after driver callbacks have been drained.
// hardware_quiesced is evidence supplied by the native device/IRQ owner, not
// an assumption made from a PCI configuration write. If stopping/isolation
// failed, private DMA storage stays quarantined. A later successful isolation
// can retry this operation. No original packet pointer is touched here:
// outstanding buffers are cancelled, not completed, during final teardown.
pub fn (mut ctx Context) finish_close(generation u64, hardware_quiesced bool) i32 {
	if ctx.backend.lock == unsafe { nil } { return error_shutdown }
	flags := ctx.backend.lock(ctx.backend.context)
	if ctx.generation != generation {
		ctx.backend.unlock(ctx.backend.context, flags)
		return error_shutdown
	}
	if ctx.state == .closed {
		ctx.backend.unlock(ctx.backend.context, flags)
		return 0
	}
	if ctx.state != .closing && ctx.state != .quarantined {
		ctx.backend.unlock(ctx.backend.context, flags)
		return error_invalid
	}
	if !hardware_quiesced {
		ctx.state = .quarantined
		ctx.backend.unlock(ctx.backend.context, flags)
		return error_busy
	}
	if ctx.operations != 0 {
		ctx.backend.unlock(ctx.backend.context, flags)
		return error_busy
	}
	ctx.state = .draining
	ctx.backend.unlock(ctx.backend.context, flags)
	for index in 0 .. max_mappings {
		if ctx.records[index].slot != .ready { continue }
		ctx.backend.release(ctx.backend.context, ctx.records[index].allocation)
		ctx.records[index] = Record{}
	}
	final_flags := ctx.backend.lock(ctx.backend.context)
	ctx.count = 0
	ctx.state = .closed
	ctx.backend.unlock(ctx.backend.context, final_flags)
	return 0
}
