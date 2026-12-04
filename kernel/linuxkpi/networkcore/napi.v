// SPDX-License-Identifier: GPL-2.0-only
// Bounded native scheduler for the non-threaded, non-busy-poll NAPI profile.
// Linux 6.6 SCHED/MISSED/DISABLE ownership transitions are preserved. The
// binding owns the original napi_struct; this module never defines its layout.
module networkcore

pub const napi_slots = 16
pub const napi_max_weight = 64

// Bit values from Linux 6.6 include/linux/netdevice.h.
pub const napi_sched = u64(1)
pub const napi_missed = u64(2)
pub const napi_disable = u64(4)
pub const napi_npsvc = u64(8)
pub const napi_listed = u64(16)
pub const napi_no_busy_poll = u64(32)
pub const napi_in_busy_poll = u64(64)
pub const napi_prefer_busy_poll = u64(128)
pub const napi_threaded = u64(256)
pub const napi_sched_threaded = u64(512)

pub struct NapiHandle {
pub:
	slot int
	generation u64
	epoch u64
}

pub struct NapiBinding {
pub:
	// Stable until remove() succeeds. Typically the original napi_struct.
	context voidptr
	poll fn (voidptr, int) int = unsafe { nil }
	// The sole callback called under the gate. This must only publish state
	// with a release store to the original Linux record; it cannot reenter,
	// sleep, or acquire any lock. External writers must use this API too.
	publish fn (voidptr, u64) = unsafe { nil }
}

pub struct NapiWake {
pub:
	context voidptr
	// IRQ-safe nonblocking notification. Called after releasing the gate.
	// The worker must check has_work() in its event wait protocol.
	signal fn (voidptr) = unsafe { nil }
}

struct NapiSlot {
mut:
	generation u64
	epoch u64
	state u64
	binding NapiBinding
	weight int
	registered bool
	queued bool
	running bool
	completed bool
	fault bool
}

pub struct NapiScheduler {
mut:
	gate Gate
	wake NapiWake
	initialized bool
	active bool
	epoch u64
	count int
	cursor int
	slots [napi_slots]NapiSlot
}

pub enum DispatchKind {
	idle
	polled
	contract_error
}

pub struct DispatchResult {
pub:
	kind DispatchKind
	handle NapiHandle
	work int
}

pub fn (mut n NapiScheduler) initialize(gate Gate, wake NapiWake) bool {
	if n.initialized || !gate.valid() || wake.signal == unsafe { nil } { return false }
	n.gate = gate
	n.wake = wake
	n.initialized = true
	return true
}

// Use the packet pool's epoch. Reuse requires removal of every previous NAPI;
// handles and callback pointers from a prior epoch can never become current.
pub fn (mut n NapiScheduler) begin_epoch(epoch u64) bool {
	if !n.initialized || epoch == 0 { return false }
	flags := n.gate.enter(n.gate.context)
	defer { n.gate.leave(n.gate.context, flags) }
	if n.active || n.count != 0 || epoch <= n.epoch { return false }
	n.epoch = epoch
	n.active = true
	return true
}

fn (n &NapiScheduler) index_of(h NapiHandle) int {
	if h.slot < 0 || h.slot >= napi_slots || h.generation == 0 || h.epoch == 0 { return -1 }
	slot := unsafe { &n.slots[h.slot] }
	if !slot.registered || slot.generation != h.generation || slot.epoch != h.epoch { return -1 }
	return h.slot
}

fn (slot &NapiSlot) publish() {
	slot.binding.publish(slot.binding.context, slot.state)
}

pub fn (mut n NapiScheduler) add(epoch u64, binding NapiBinding, weight int, flags u64) ?NapiHandle {
	if !n.initialized || binding.context == unsafe { nil }
		|| binding.poll == unsafe { nil } || binding.publish == unsafe { nil }
		|| weight < 1 || weight > napi_max_weight || (flags & ~napi_no_busy_poll) != 0 { return none }
	irq := n.gate.enter(n.gate.context)
	defer { n.gate.leave(n.gate.context, irq) }
	if !n.active || epoch != n.epoch { return none }
	for i in 0 .. napi_slots {
		if n.slots[i].registered && n.slots[i].binding.context == binding.context { return none }
	}
	for i in 0 .. napi_slots {
		mut slot := unsafe { &n.slots[i] }
		if slot.registered || slot.generation == ~u64(0) { continue }
		slot.generation++
		slot.epoch = epoch
		slot.state = napi_sched | napi_npsvc | napi_listed | flags
		slot.binding = binding
		slot.weight = weight
		slot.registered = true
		slot.queued = false
		slot.running = false
		slot.completed = false
		slot.fault = false
		n.count++
		slot.publish()
		return NapiHandle{slot: i, generation: slot.generation, epoch: epoch}
	}
	return none
}

pub fn (mut n NapiScheduler) enable(h NapiHandle) bool {
	if !n.initialized { return false }
	irq := n.gate.enter(n.gate.context)
	defer { n.gate.leave(n.gate.context, irq) }
	index := n.index_of(h)
	if index < 0 || !n.active || h.epoch != n.epoch { return false }
	mut slot := unsafe { &n.slots[index] }
	if slot.fault || slot.running || slot.queued || (slot.state & napi_disable) != 0
		|| (slot.state & (napi_sched | napi_npsvc)) != (napi_sched | napi_npsvc) { return false }
	// Like napi_enable(), do not erase MISSED or caller-set NO_BUSY_POLL.
	slot.state &= ~(napi_sched | napi_npsvc)
	slot.publish()
	return true
}

// Equivalent to napi_schedule_prep(). A true return MUST be followed by
// enqueue(), even if disable/end_epoch wins the race in between those calls.
pub fn (mut n NapiScheduler) prepare(h NapiHandle) bool {
	if !n.initialized { return false }
	irq := n.gate.enter(n.gate.context)
	defer { n.gate.leave(n.gate.context, irq) }
	index := n.index_of(h)
	if index < 0 || !n.active || h.epoch != n.epoch { return false }
	mut slot := unsafe { &n.slots[index] }
	if slot.fault || (slot.state & napi_disable) != 0 { return false }
	already := (slot.state & napi_sched) != 0
	slot.state |= napi_sched
	if already { slot.state |= napi_missed }
	slot.publish()
	return !already
}

// Equivalent to __napi_schedule() after prepare succeeds. DISABLE does not
// reject an already acquired SCHED owner: it must enter the worker to drain.
pub fn (mut n NapiScheduler) enqueue(h NapiHandle) bool {
	if !n.initialized { return false }
	irq := n.gate.enter(n.gate.context)
	index := n.index_of(h)
	if index < 0 {
		n.gate.leave(n.gate.context, irq)
		return false
	}
	mut slot := unsafe { &n.slots[index] }
	if slot.fault || slot.queued || (slot.state & napi_sched) == 0
		|| (slot.state & napi_npsvc) != 0 {
		n.gate.leave(n.gate.context, irq)
		return false
	}
	slot.queued = true
	n.gate.leave(n.gate.context, irq)
	n.wake.signal(n.wake.context)
	return true
}

pub fn (mut n NapiScheduler) schedule(h NapiHandle) bool {
	if !n.prepare(h) { return false }
	return n.enqueue(h)
}

// Under the gate. Returns whether the driver may reenable device interrupts.
// No GRO or deferred-IRQ timer is advertised by this bounded profile.
fn (mut n NapiScheduler) complete_locked(index int) bool {
	mut slot := unsafe { &n.slots[index] }
	old := slot.state
	if (old & (napi_npsvc | napi_in_busy_poll)) != 0 || (old & napi_sched) == 0 { return false }
	slot.queued = false
	slot.state = old & ~(napi_missed | napi_sched | napi_sched_threaded | napi_prefer_busy_poll)
	if (old & napi_missed) != 0 {
		slot.state |= napi_sched
		slot.queued = true
	}
	slot.publish()
	return (old & napi_missed) == 0
}

// Called by the current poll callback, at most once per invocation. A later
// IRQ can schedule the same NAPI before this callback returns; the running pin
// prevents concurrent poll/reuse, and completed prevents clearing that new work.
pub fn (mut n NapiScheduler) complete(h NapiHandle, work_done int) bool {
	if !n.initialized { return false }
	irq := n.gate.enter(n.gate.context)
	index := n.index_of(h)
	if index < 0 {
		n.gate.leave(n.gate.context, irq)
		return false
	}
	mut slot := unsafe { &n.slots[index] }
	if slot.fault || !slot.running || slot.completed || work_done < 0
		|| work_done > slot.weight || (slot.state & napi_sched) == 0 {
		n.gate.leave(n.gate.context, irq)
		return false
	}
	slot.completed = true
	result := n.complete_locked(index)
	wake := slot.queued
	n.gate.leave(n.gate.context, irq)
	if wake { n.wake.signal(n.wake.context) }
	return result
}

// Nonblocking first half of napi_disable(). The binding waits in process
// context with its native event mechanism, then calls disable_finish().
pub fn (mut n NapiScheduler) disable_begin(h NapiHandle) bool {
	if !n.initialized { return false }
	irq := n.gate.enter(n.gate.context)
	defer { n.gate.leave(n.gate.context, irq) }
	index := n.index_of(h)
	if index < 0 { return false }
	mut slot := unsafe { &n.slots[index] }
	if (slot.state & (napi_npsvc | napi_disable)) != 0 { return false }
	slot.state |= napi_disable
	slot.publish()
	return true
}

// In addition to Linux's SCHED ownership wait, retain the native callback
// pointer until poll returns. No native context may be freed sooner.
pub fn (mut n NapiScheduler) disable_finish(h NapiHandle) bool {
	if !n.initialized { return false }
	irq := n.gate.enter(n.gate.context)
	defer { n.gate.leave(n.gate.context, irq) }
	index := n.index_of(h)
	if index < 0 { return false }
	mut slot := unsafe { &n.slots[index] }
	if slot.running || slot.queued || (slot.state & napi_disable) == 0
		|| (slot.state & (napi_sched | napi_npsvc)) != 0 { return false }
	slot.state |= napi_sched | napi_npsvc
	slot.state &= ~(napi_disable | napi_threaded | napi_prefer_busy_poll)
	slot.publish()
	return true
}

// Closing admission starts disable on enabled instances. Already prepared or
// running work still drains; keep MMIO, IRQ and driver context alive until all
// instances finish disable and remove succeeds.
pub fn (mut n NapiScheduler) end_epoch(epoch u64) bool {
	if !n.initialized { return false }
	irq := n.gate.enter(n.gate.context)
	if !n.active || epoch != n.epoch {
		n.gate.leave(n.gate.context, irq)
		return false
	}
	n.active = false
	mut wake := false
	for i in 0 .. napi_slots {
		mut slot := unsafe { &n.slots[i] }
		if !slot.registered { continue }
		if (slot.state & napi_npsvc) == 0 {
			slot.state |= napi_disable
			slot.publish()
		}
		if slot.queued { wake = true }
	}
	n.gate.leave(n.gate.context, irq)
	if wake { n.wake.signal(n.wake.context) }
	return true
}

pub fn (mut n NapiScheduler) remove(h NapiHandle) bool {
	if !n.initialized { return false }
	irq := n.gate.enter(n.gate.context)
	defer { n.gate.leave(n.gate.context, irq) }
	index := n.index_of(h)
	if index < 0 { return false }
	mut slot := unsafe { &n.slots[index] }
	if slot.running || slot.queued || (slot.state & napi_disable) != 0
		|| (slot.state & (napi_sched | napi_npsvc)) != (napi_sched | napi_npsvc) { return false }
	slot.state &= ~napi_listed
	slot.publish()
	slot.registered = false
	// Clear pointers only after every callback has returned.
	slot.binding = NapiBinding{}
	n.count--
	return true
}

pub fn (mut n NapiScheduler) state(h NapiHandle) ?u64 {
	if !n.initialized { return none }
	irq := n.gate.enter(n.gate.context)
	defer { n.gate.leave(n.gate.context, irq) }
	index := n.index_of(h)
	if index < 0 { return none }
	return n.slots[index].state
}

pub fn (mut n NapiScheduler) has_work() bool {
	if !n.initialized { return false }
	irq := n.gate.enter(n.gate.context)
	defer { n.gate.leave(n.gate.context, irq) }
	for i in 0 .. napi_slots {
		if n.slots[i].registered && n.slots[i].queued && !n.slots[i].running { return true }
	}
	return false
}

// Dispatch one bounded poll in worker context. Full-budget returns retain
// SCHED and requeue; a pending disable completes the scheduler's ownership.
// Drivers completing a poll must return less than budget (Linux NAPI contract).
// Invalid callbacks are quarantined and reported: the native caller must
// mask/fence that device before releasing DMA mappings or driver storage.
pub fn (mut n NapiScheduler) dispatch_one() DispatchResult {
	if !n.initialized { return DispatchResult{} }
	mut irq := n.gate.enter(n.gate.context)
	mut index := -1
	for step in 0 .. napi_slots {
		i := (n.cursor + step) % napi_slots
		if n.slots[i].registered && n.slots[i].queued && !n.slots[i].running {
			index = i
			break
		}
	}
	if index < 0 {
		n.gate.leave(n.gate.context, irq)
		return DispatchResult{}
	}
	mut slot := unsafe { &n.slots[index] }
	n.cursor = (index + 1) % napi_slots
	slot.queued = false
	slot.running = true
	slot.completed = false
	handle := NapiHandle{slot: index, generation: slot.generation, epoch: slot.epoch}
	binding := slot.binding
	weight := slot.weight
	n.gate.leave(n.gate.context, irq)

	work := binding.poll(binding.context, weight)

	irq = n.gate.enter(n.gate.context)
	// remove and reuse cannot pass the running pin during the callback.
	slot.running = false
	mut kind := DispatchKind.polled
	if work < 0 || work > weight || (work < weight && !slot.completed)
		|| (work == weight && slot.completed) {
		slot.fault = true
		slot.queued = false
		slot.state &= ~(napi_sched | napi_missed | napi_sched_threaded | napi_prefer_busy_poll)
		slot.state |= napi_disable
		slot.publish()
		kind = .contract_error
	} else if work == weight {
		if (slot.state & napi_disable) != 0 {
			n.complete_locked(index)
		} else {
			slot.queued = true
		}
	}
	n.gate.leave(n.gate.context, irq)
	// Wake synchronize/disable waiters after dropping the callback pin, even
	// when normal completion leaves no queued work and no DISABLE bit.
	n.wake.signal(n.wake.context)
	return DispatchResult{kind: kind, handle: handle, work: work}
}

// Readiness for native napi_synchronize. Mask the source before waiting.
// This does not disable future scheduling; running also pins callback storage.
pub fn (mut n NapiScheduler) quiescent(h NapiHandle) bool {
	if !n.initialized { return false }
	irq := n.gate.enter(n.gate.context)
	defer { n.gate.leave(n.gate.context, irq) }
	index := n.index_of(h)
	if index < 0 { return false }
	slot := unsafe { &n.slots[index] }
	return !slot.running && !slot.queued && (slot.state & napi_sched) == 0
}

pub fn (mut n NapiScheduler) empty() bool {
	if !n.initialized { return true }
	irq := n.gate.enter(n.gate.context)
	defer { n.gate.leave(n.gate.context, irq) }
	return n.count == 0
}
