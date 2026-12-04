// SPDX-License-Identifier: GPL-2.0-only
// Linear packet storage and ownership for the LinuxKPI Ethernet adapter.
// This is a native backing-store API, NOT a replacement for struct sk_buff.
// The binding keeps Linux's original records and calls these ownership
// boundaries. Every mutation is serialized by the supplied IRQ-safe gate.
module networkcore

pub const packet_slots = 512
pub const packet_storage_size = 4096
pub const ethernet_header_size = 14
pub const max_frame_size = 1522

pub struct Gate {
pub:
	context voidptr
	enter fn (voidptr) u64 = unsafe { nil }
	leave fn (voidptr, u64) = unsafe { nil }
}

fn (g Gate) valid() bool {
	return g.enter != unsafe { nil } && g.leave != unsafe { nil }
}

pub enum PacketKind {
	tx
	rx
}

enum PacketPhase {
	free
	caller
	transmit
	driver
	receive
	consumed
}

pub struct PacketHandle {
pub:
	slot int
	generation u64
	epoch u64
}

pub struct PacketView {
pub:
	// Borrowed while the caller owns a reference. No alignment or direct-DMA
	// promise: the native DMA adapter must own/map suitable device storage.
	storage &u8
	storage_size u32
	offset u32
	length u32
	references u32
	kind PacketKind
}

@[aligned: 64]
struct PacketSlot {
mut:
	bytes [packet_storage_size]u8
	generation u64
	epoch u64
	references u32
	pins u32
	offset u32
	length u32
	kind PacketKind
	phase PacketPhase
}

pub struct PacketPool {
mut:
	gate Gate
	initialized bool
	active bool
	epoch u64
	live u32
	pins u32
	allocations u64
	reclaims u64
	slots [packet_slots]PacketSlot
}

pub struct PoolStats {
pub:
	epoch u64
	active bool
	live_packets u32
	references u64
	pins u32
	allocations u64
	reclaims u64
}

// The caller supplies zeroed, stable storage and keeps the gate alive until
// shutdown is complete. Initialization is once-only; resetting a used pool
// would make an old generation appear valid.
pub fn (mut p PacketPool) initialize(gate Gate) bool {
	if p.initialized || !gate.valid() { return false }
	p.gate = gate
	p.initialized = true
	return true
}

// A new device epoch is admitted only after every prior packet and callback
// has retired. Epoch/generation counters never wrap back to a valid token.
pub fn (mut p PacketPool) begin_epoch() u64 {
	if !p.initialized { return 0 }
	flags := p.gate.enter(p.gate.context)
	defer { p.gate.leave(p.gate.context, flags) }
	if p.active || p.live != 0 || p.pins != 0 || p.epoch == ~u64(0) { return 0 }
	p.epoch++
	p.active = true
	return p.epoch
}

// Stop admitting work. This is nonblocking: already entered callbacks finish.
// Detach/reuse follows stats().pins == 0 and retirement of driver-owned packets.
pub fn (mut p PacketPool) end_epoch(epoch u64) bool {
	if !p.initialized { return false }
	flags := p.gate.enter(p.gate.context)
	defer { p.gate.leave(p.gate.context, flags) }
	if !p.active || epoch != p.epoch { return false }
	p.active = false
	return true
}

fn (p &PacketPool) index_of(h PacketHandle) int {
	if h.slot < 0 || h.slot >= packet_slots || h.generation == 0 || h.epoch == 0 { return -1 }
	slot := unsafe { &p.slots[h.slot] }
	if slot.phase == .free || slot.generation != h.generation || slot.epoch != h.epoch { return -1 }
	return h.slot
}

fn (mut p PacketPool) retire(index int) {
	mut slot := unsafe { &p.slots[index] }
	if slot.references != 0 || slot.pins != 0 { return }
	slot.phase = .free
	slot.offset = 0
	slot.length = 0
	p.live--
	p.reclaims++
}

pub fn (mut p PacketPool) allocate(epoch u64, kind PacketKind, headroom u32) ?PacketHandle {
	if !p.initialized || headroom > u32(packet_storage_size) { return none }
	flags := p.gate.enter(p.gate.context)
	defer { p.gate.leave(p.gate.context, flags) }
	if !p.active || epoch != p.epoch { return none }
	for i in 0 .. packet_slots {
		mut slot := unsafe { &p.slots[i] }
		if slot.phase != .free || slot.generation == ~u64(0) { continue }
		for j in 0 .. packet_storage_size { slot.bytes[j] = 0 }
		slot.generation++
		slot.epoch = epoch
		slot.references = 1
		slot.pins = 0
		slot.offset = headroom
		slot.length = 0
		slot.kind = kind
		slot.phase = .caller
		p.live++
		p.allocations++
		return PacketHandle{slot: i, generation: slot.generation, epoch: epoch}
	}
	return none
}

// Span validation is separate from Ethernet validation: RX allocation and
// original skb inlines may build an empty buffer before completing a frame.
pub fn (mut p PacketPool) set_span(h PacketHandle, offset u32, length u32) bool {
	if !p.initialized || offset > u32(packet_storage_size)
		|| length > u32(packet_storage_size) - offset { return false }
	flags := p.gate.enter(p.gate.context)
	defer { p.gate.leave(p.gate.context, flags) }
	index := p.index_of(h)
	if index < 0 { return false }
	mut slot := unsafe { &p.slots[index] }
	if slot.phase != .caller || slot.references != 1 || slot.pins != 0 { return false }
	slot.offset = offset
	slot.length = length
	return true
}

pub fn (mut p PacketPool) copy_frame(h PacketHandle, data &u8, length u32) bool {
	if !p.initialized || data == unsafe { nil } || length < ethernet_header_size
		|| length > max_frame_size { return false }
	flags := p.gate.enter(p.gate.context)
	defer { p.gate.leave(p.gate.context, flags) }
	index := p.index_of(h)
	if index < 0 { return false }
	mut slot := unsafe { &p.slots[index] }
	if slot.phase != .caller || slot.references != 1 || slot.pins != 0
		|| length > u32(packet_storage_size) - slot.offset { return false }
	for i in u32(0) .. length {
		unsafe { slot.bytes[slot.offset + i] = data[i] }
	}
	slot.length = length
	return true
}

pub fn (mut p PacketPool) view(h PacketHandle) ?PacketView {
	if !p.initialized { return none }
	flags := p.gate.enter(p.gate.context)
	defer { p.gate.leave(p.gate.context, flags) }
	index := p.index_of(h)
	if index < 0 || p.slots[index].references == 0 { return none }
	slot := unsafe { &p.slots[index] }
	return PacketView{
		storage: unsafe { &slot.bytes[0] }
		storage_size: u32(packet_storage_size)
		offset: slot.offset
		length: slot.length
		references: slot.references
		kind: slot.kind
	}
}

pub fn (mut p PacketPool) retain(h PacketHandle) bool {
	if !p.initialized { return false }
	flags := p.gate.enter(p.gate.context)
	defer { p.gate.leave(p.gate.context, flags) }
	index := p.index_of(h)
	if index < 0 { return false }
	mut slot := unsafe { &p.slots[index] }
	// A callback pin alone cannot resurrect an already consumed skb.
	if slot.references == 0 || slot.references == ~u32(0) { return false }
	slot.references++
	return true
}

pub fn (mut p PacketPool) release(h PacketHandle) bool {
	if !p.initialized { return false }
	flags := p.gate.enter(p.gate.context)
	defer { p.gate.leave(p.gate.context, flags) }
	index := p.index_of(h)
	if index < 0 || p.slots[index].references == 0 { return false }
	p.slots[index].references--
	p.retire(index)
	return true
}

pub enum TxVerdict {
	ok
	busy
}

pub enum TxOutcome {
	rejected
	accepted
	busy
	contract_error
}

pub struct TxBackend {
pub:
	context voidptr
	// Called without the gate. OK consumes the submitted reference; BUSY
	// leaves it with the caller. Completion may release it before return.
	start fn (voidptr, PacketHandle, &u8, u32) TxVerdict = unsafe { nil }
}

// This pin survives synchronous completion/free in ndo_start_xmit. It is
// independent of skb references, so an erroneous second release cannot consume
// the return-path pin and let a reused slot be mistaken for the old packet.
pub fn (mut p PacketPool) transmit(h PacketHandle, backend TxBackend) TxOutcome {
	if !p.initialized || backend.start == unsafe { nil } { return .rejected }
	mut flags := p.gate.enter(p.gate.context)
	index := p.index_of(h)
	if index < 0 || !p.active || h.epoch != p.epoch {
		p.gate.leave(p.gate.context, flags)
		return .rejected
	}
	mut slot := unsafe { &p.slots[index] }
	if slot.kind != .tx || slot.phase != .caller || slot.references == 0
		|| slot.length < ethernet_header_size || slot.length > max_frame_size {
		p.gate.leave(p.gate.context, flags)
		return .rejected
	}
	slot.phase = .transmit
	slot.pins++
	p.pins++
	data := unsafe { &slot.bytes[0] + slot.offset }
	length := slot.length
	p.gate.leave(p.gate.context, flags)

	verdict := backend.start(backend.context, h, data, length)

	flags = p.gate.enter(p.gate.context)
	// The private callback pin makes the slot and its generation stable.
	mut result := TxOutcome.accepted
	if verdict == .busy {
		if slot.references == 0 {
			result = .contract_error
			slot.phase = .consumed
		} else {
			result = .busy
			slot.phase = .caller
		}
	} else {
		slot.phase = .driver
	}
	slot.pins--
	p.pins--
	p.retire(index)
	p.gate.leave(p.gate.context, flags)
	return result
}

pub enum RxOutcome {
	rejected
	delivered
	dropped
	contract_error
}

pub struct RxBackend {
pub:
	context voidptr
	// Full Ethernet frame, borrowed only for this call. The consumer copies
	// it before returning. It must not release the pool's submitted reference.
	input fn (voidptr, u64, &u8, u32) bool = unsafe { nil }
}

// The network receive boundary consumes exactly one reference even when the
// device epoch is closed/stale or input rejects the frame. A duplicate receive
// does not consume a second reference retained by another owner.
pub fn (mut p PacketPool) receive(h PacketHandle, expected_epoch u64, backend RxBackend) RxOutcome {
	if !p.initialized { return .rejected }
	mut flags := p.gate.enter(p.gate.context)
	index := p.index_of(h)
	if index < 0 {
		p.gate.leave(p.gate.context, flags)
		return .rejected
	}
	mut slot := unsafe { &p.slots[index] }
	if slot.kind != .rx || slot.phase != .caller || slot.references == 0 {
		p.gate.leave(p.gate.context, flags)
		return .rejected
	}
	slot.phase = .receive
	slot.pins++
	p.pins++
	admitted := p.active && h.epoch == p.epoch && expected_epoch == h.epoch
		&& slot.length >= ethernet_header_size && slot.length <= max_frame_size
		&& backend.input != unsafe { nil }
	data := unsafe { &slot.bytes[0] + slot.offset }
	length := slot.length
	p.gate.leave(p.gate.context, flags)

	accepted := if admitted { backend.input(backend.context, h.epoch, data, length) } else { false }

	flags = p.gate.enter(p.gate.context)
	mut result := if accepted { RxOutcome.delivered } else { RxOutcome.dropped }
	slot.phase = .consumed
	if slot.references == 0 {
		result = .contract_error
	} else {
		slot.references--
	}
	slot.pins--
	p.pins--
	p.retire(index)
	p.gate.leave(p.gate.context, flags)
	return result
}

pub fn (mut p PacketPool) stats() PoolStats {
	if !p.initialized { return PoolStats{} }
	flags := p.gate.enter(p.gate.context)
	defer { p.gate.leave(p.gate.context, flags) }
	mut references := u64(0)
	for i in 0 .. packet_slots { references += p.slots[i].references }
	return PoolStats{
		epoch: p.epoch
		active: p.active
		live_packets: p.live
		references: references
		pins: p.pins
		allocations: p.allocations
		reclaims: p.reclaims
	}
}
