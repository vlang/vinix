// SPDX-License-Identifier: GPL-2.0-only
// Native single-port runtime. Original Linux records stay in the ABI facade;
// all callbacks below carry scalar backing handles rather than copied layouts.
@[has_globals]
module linuxkpi

#include "linuxkpi_network_native_abi.h"
#include <stack_slots.h>

import event
import event.eventstruct
import klock
import lib
import linuxkpi.networkcore
import proc
import sched
import socket.inet

const network_tx_slots = 64
type NetworkCreate = fn (voidptr, u64, u32, u64, voidptr, u32, u32, u32) bool
type NetworkReady = fn (voidptr) bool
type NetworkSubmit = fn (voidptr, u64, u32, u64) bool
type NetworkDiscard = fn (voidptr, u64, u32, u64)
type NetworkFence = fn (voidptr)
type NetworkPoll = fn (voidptr, i32) i32
type NetworkPublish = fn (voidptr, u64)

// Explicit caller-stack storage preserves the fixed-array inet boundary.
// The original MAC pointer remains borrowed only for this synchronous call.
struct NetworkMac {
mut:
	bytes [6]u8
}

struct NetworkOps {
	context voidptr
	create NetworkCreate = unsafe { nil }
	ready NetworkReady = unsafe { nil }
	submit NetworkSubmit = unsafe { nil }
	discard NetworkDiscard = unsafe { nil }
	fence NetworkFence = unsafe { nil }
}

enum NetworkPhase {
	idle
	prepared
	attaching
	attached
	closing
	finishing
}

struct NetworkTx {
mut:
	handle networkcore.PacketHandle
	prepared bool
}

struct NetworkPort {
mut:
	phase NetworkPhase
	epoch u64
	ops NetworkOps
	carrier bool
	carrier_pending bool
	io_running u32
	tx_running bool
	tx_blocked bool
	tx_woken bool
	fault bool
	fenced bool
	head int
	count int
	queue [network_tx_slots]NetworkTx
}

struct NetworkNapi {
mut:
	used bool
	original voidptr
	poll NetworkPoll = unsafe { nil }
	publish NetworkPublish = unsafe { nil }
	handle networkcore.NapiHandle
}

__global (
	network_init_lock klock.Lock
	network_port_lock klock.Lock
	network_packet_lock klock.Lock
	network_napi_lock klock.Lock
	network_event eventstruct.Event
	network_init_state int
	network_core_ready bool
	network_worker_owner voidptr
	network_port NetworkPort
	network_packets networkcore.PacketPool
	network_scheduler networkcore.NapiScheduler
	network_napis [networkcore.napi_slots]NetworkNapi
)

fn network_gate_enter(context voidptr) u64 {
	mut gate_lock := unsafe { &klock.Lock(context) }
	gate_lock.acquire()
	return 0
}

fn network_gate_leave(context voidptr, _ u64) {
	mut gate_lock := unsafe { &klock.Lock(context) }
	gate_lock.release()
}

fn network_notify() {
	// Generation waiters observe a notification even with no listener yet.
	// Do not accumulate one pending event for every packet while awake.
	event.trigger(mut network_event, true)
}

fn network_napi_wake(_ voidptr) {
	network_notify()
}

fn network_wait_allowed() bool {
	return may_sleep() && voidptr(proc.current_thread()) != network_worker_owner
}

fn network_bootstrap() bool {
	if !network_wait_allowed() { return false }
	network_init_lock.acquire()
	if network_init_state == 2 {
		network_init_lock.release()
		return true
	}
	if network_init_state != 0 {
		network_init_lock.release()
		return false
	}
	network_init_state = 1
	if !network_core_ready {
		// Initialization and epoch retirement are runtime operations. Keep them
		// outside assertions, which production builds omit entirely.
		if !network_packets.initialize(networkcore.Gate{
			context: unsafe { &network_packet_lock }
			enter: network_gate_enter
			leave: network_gate_leave
		}) {
			network_init_lock.release()
			lib.kpanic(unsafe { nil }, c'linuxkpi: network packet pool initialization failed')
		}
		if !network_scheduler.initialize(networkcore.Gate{
			context: unsafe { &network_napi_lock }
			enter: network_gate_enter
			leave: network_gate_leave
		}, networkcore.NapiWake{signal: network_napi_wake}) {
			network_init_lock.release()
			lib.kpanic(unsafe { nil }, c'linuxkpi: network NAPI scheduler initialization failed')
		}
		network_core_ready = true
	}
	network_init_lock.release()
	worker := sched.try_new_kernel_thread(voidptr(network_worker), unsafe { nil }) or {
		network_init_lock.acquire()
		network_init_state = 0
		network_init_lock.release()
		return false
	}
	network_worker_owner = voidptr(worker)
	if !sched.enqueue_thread(worker, false) {
		network_worker_owner = unsafe { nil }
		sched.discard_unstarted_thread(worker)
		network_init_lock.acquire()
		network_init_state = 0
		network_init_lock.release()
		return false
	}
	network_init_lock.acquire()
	network_init_state = 2
	network_init_lock.release()
	return true
}

// The permanent worker and fixed backing are initialized once, on first use.
// A failed bootstrap retains no thread. Begin is called before original NAPI
// registration; attach is deferred until successful probe and ndo_open return.
@[export: 'vinix_linuxkpi_network_begin']
fn network_begin(context voidptr, create voidptr, ready voidptr, submit voidptr, discard voidptr, fence voidptr) u64 {
	if context == unsafe { nil } || create == unsafe { nil } || ready == unsafe { nil } || submit == unsafe { nil }
		|| discard == unsafe { nil } || fence == unsafe { nil }
		|| !network_random_ready() || !network_bootstrap() { return 0 }
	network_port_lock.acquire()
	defer { network_port_lock.release() }
	if network_port.phase != .idle { return 0 }
	epoch := network_packets.begin_epoch()
	if epoch == 0 { return 0 }
	if !network_scheduler.begin_epoch(epoch) {
		network_packets.end_epoch(epoch)
		return 0
	}
	network_port.epoch = epoch
	network_port.ops = NetworkOps{
		context: context
		create: unsafe { NetworkCreate(create) }
		ready: unsafe { NetworkReady(ready) }
		submit: unsafe { NetworkSubmit(submit) }
		discard: unsafe { NetworkDiscard(discard) }
		fence: unsafe { NetworkFence(fence) }
	}
	network_port.carrier = false
	network_port.carrier_pending = false
	network_port.io_running = 0
	network_port.tx_running = false
	network_port.tx_blocked = false
	network_port.tx_woken = false
	network_port.fault = false
	network_port.fenced = false
	network_port.head = 0
	network_port.count = 0
	network_port.phase = .prepared
	return epoch
}

@[export: 'vinix_linuxkpi_network_attach']
fn network_attach(epoch u64, mac &u8) bool {
	if mac == unsafe { nil } || !network_wait_allowed() { return false }
	network_port_lock.acquire()
	if network_port.epoch != epoch || network_port.phase != .prepared {
		network_port_lock.release()
		return false
	}
	network_port.phase = .attaching
	// Pin the port across inet I/O. Fault fencing may close this epoch while
	// attach is outside the gate, but finish/reuse cannot overtake its undo.
	network_port.io_running++
	network_port_lock.release()
	address := unsafe { &NetworkMac(C.vinix_stack_alloc(sizeof(NetworkMac))) }
	unsafe { C.memcpy(&address.bytes[0], mac, 6) }
	attached := inet.attach_if_idle(unsafe { &address.bytes }, inet.driver_linuxkpi)
	network_port_lock.acquire()
	current := network_port.epoch == epoch && network_port.phase == .attaching && !network_port.fault
	if current {
		network_port.phase = if attached { NetworkPhase.attached } else { NetworkPhase.prepared }
		if attached { network_port.carrier_pending = true }
	}
	network_port_lock.release()
	if attached && !current { inet.detach_owned(inet.driver_linuxkpi) }
	network_port_lock.acquire()
	network_port.io_running--
	network_port_lock.release()
	network_notify()
	return attached && current
}

// Carrier changes are deferred: an IRQ or ndo callback never enters lwIP.
// Reporting a link before attach is valid; publication waits for successful
// probe/open and attach. Stale epochs cannot alter the next port.
@[export: 'vinix_linuxkpi_network_carrier']
fn network_carrier(epoch u64, up bool) bool {
	network_port_lock.acquire()
	if network_port.epoch != epoch || network_port.phase == .idle
		|| network_port.phase == .closing || network_port.phase == .finishing {
		network_port_lock.release()
		return false
	}
	network_port.carrier = up
	network_port.carrier_pending = true
	if up { network_port.tx_blocked = false }
	network_port_lock.release()
	network_notify()
	return true
}

@[export: 'vinix_linuxkpi_network_tx_wake']
fn network_tx_wake(epoch u64) bool {
	network_port_lock.acquire()
	if network_port.epoch != epoch || network_port.phase == .idle
		|| network_port.phase == .finishing {
		network_port_lock.release()
		return false
	}
	network_port.tx_woken = true
	network_port.tx_blocked = false
	network_port_lock.release()
	network_notify()
	return true
}

// Called by lwIP under inet's net_lock. Copy its borrowed stack frame before
// returning; the worker enters the original driver without holding net_lock.
@[export: 'vinix_linuxkpi_network_send']
fn network_send(frame voidptr, length u64) i32 {
	if frame == unsafe { nil } || length < u64(networkcore.ethernet_header_size)
		|| length > u64(networkcore.max_frame_size) { return -22 }
	network_port_lock.acquire()
	if network_port.phase != .attached || !network_port.carrier || network_port.fault {
		network_port_lock.release()
		return -19
	}
	if network_port.count == network_tx_slots {
		network_port_lock.release()
		return -11
	}
	h := network_packets.allocate(network_port.epoch, .tx, 32) or {
		network_port_lock.release()
		return -12
	}
	if !network_packets.copy_frame(h, unsafe { &u8(frame) }, u32(length)) {
		network_packets.release(h)
		network_port_lock.release()
		return -22
	}
	index := (network_port.head + network_port.count) % network_tx_slots
	network_port.queue[index] = NetworkTx{handle: h}
	network_port.count++
	network_port_lock.release()
	network_notify()
	return 0
}

fn network_apply_carrier() bool {
	network_port_lock.acquire()
	if (network_port.phase != .attached && network_port.phase != .closing)
		|| !network_port.carrier_pending {
		network_port_lock.release()
		return false
	}
	up := network_port.phase == .attached && network_port.carrier
	network_port.carrier_pending = false
	network_port.io_running++
	network_port_lock.release()
	inet.set_link(inet.driver_linuxkpi, up)
	network_port_lock.acquire()
	network_port.io_running--
	network_port_lock.release()
	network_notify()
	return true
}

fn network_tx_start(_ voidptr, h networkcore.PacketHandle, _ &u8, _ u32) networkcore.TxVerdict {
	// tx_running pins this immutable operation table until the callback returns.
	accepted := network_port.ops.submit(network_port.ops.context, h.epoch, u32(h.slot), h.generation)
	return if accepted { networkcore.TxVerdict.ok } else { networkcore.TxVerdict.busy }
}

fn network_fault(epoch u64) {
	network_port_lock.acquire()
	if network_port.epoch != epoch || network_port.phase == .idle
		|| network_port.phase == .finishing || network_port.fenced {
		network_port_lock.release()
		return
	}
	network_port.fault = true
	network_port.fenced = true
	network_port.phase = .closing
	network_port.carrier = false
	network_port.carrier_pending = true
	network_port.tx_blocked = false
	network_packets.end_epoch(network_port.epoch)
	ops := network_port.ops
	network_port.io_running++
	network_port_lock.release()
	// Hardware/IRQ fencing only. Resource destruction follows explicit drain.
	ops.fence(ops.context)
	network_port_lock.acquire()
	network_port.io_running--
	network_port_lock.release()
	network_notify()
}

fn network_tx_once() bool {
	network_port_lock.acquire()
	if network_port.count == 0 || network_port.tx_running
		|| (network_port.tx_blocked && network_port.phase != .closing) {
		network_port_lock.release()
		return false
	}
	index := network_port.head
	mut entry := network_port.queue[index]
	ops := network_port.ops
	closing := network_port.phase == .closing
	network_port.tx_running = true
	network_port.tx_woken = false
	network_port_lock.release()

	mut result := networkcore.TxOutcome.rejected
	if !closing && !ops.ready(ops.context) {
		result = .busy
	} else if !closing {
		if !entry.prepared {
			if view := network_packets.view(entry.handle) {
				// true attaches the existing backing hold to an original skb;
				// false leaves it with this queue and retains no Linux record.
				entry.prepared = ops.create(ops.context, entry.handle.epoch,
					u32(entry.handle.slot), entry.handle.generation,
					view.storage, view.storage_size, view.offset, view.length)
			}
		}
		if entry.prepared {
			result = network_packets.transmit(entry.handle,
				networkcore.TxBackend{start: network_tx_start})
		}
	}

	network_port_lock.acquire()
	keep := result == .busy && network_port.phase != .closing && !network_port.fault
	if keep {
		network_port.queue[index].prepared = entry.prepared
		// Preserve a wake that raced with ndo_start_xmit or its BUSY return.
		network_port.tx_blocked = !network_port.tx_woken
		blocked := network_port.tx_blocked
		network_port.tx_running = false
		network_port_lock.release()
		network_notify()
		return !blocked
	}
	network_port_lock.release()

	if result != .accepted && result != .contract_error {
		if entry.prepared {
			ops.discard(ops.context, entry.handle.epoch, u32(entry.handle.slot), entry.handle.generation)
		} else {
			network_packets.release(entry.handle)
		}
	}
	network_port_lock.acquire()
	network_port.queue[index] = NetworkTx{}
	network_port.head = (network_port.head + 1) % network_tx_slots
	network_port.count--
	network_port.tx_running = false
	network_port_lock.release()
	if result == .contract_error { network_fault(entry.handle.epoch) }
	network_notify()
	return true
}

fn network_worker(_ voidptr) {
	for {
		generation := event.generation(mut network_event)
		mut progress := false
		for _ in 0 .. 32 {
			carrier := network_apply_carrier()
			transmit := network_tx_once()
			poll := network_scheduler.dispatch_one()
			if poll.kind == .contract_error { network_fault(poll.handle.epoch) }
			if !carrier && !transmit && poll.kind == .idle { break }
			progress = true
		}
		if progress {
			sched.reschedule()
			continue
		}
		event.await_one_from_generation(mut network_event, true, generation) or {}
	}
}

@[export: 'vinix_linuxkpi_network_close_begin']
fn network_close_begin(epoch u64) bool {
	network_port_lock.acquire()
	if network_port.epoch != epoch
		|| (network_port.phase != .prepared && network_port.phase != .attached) {
		network_port_lock.release()
		return false
	}
	network_port.phase = .closing
	network_port.carrier = false
	network_port.carrier_pending = true
	network_port.tx_blocked = false
	network_packets.end_epoch(epoch)
	network_port_lock.release()
	network_notify()
	return true
}

// Drain native submissions before calling ndo_stop. Original NAPI disable
// and ring cleanup still belong to ndo_stop; they are not skipped here.
@[export: 'vinix_linuxkpi_network_tx_drain']
fn network_tx_drain(epoch u64) bool {
	if !network_wait_allowed() { return false }
	for {
		generation := event.generation(mut network_event)
		network_port_lock.acquire()
		valid := network_port.epoch == epoch && network_port.phase == .closing
		drained := network_port.count == 0 && !network_port.tx_running && network_port.io_running == 0
		network_port_lock.release()
		if !valid { return false }
		if drained { return true }
		event.await_one_from_generation(mut network_event, true, generation) or {}
	}
}

// Call after ndo_stop and NAPI removal, before freeing original net_device
// and callback context storage. A false result retains the whole context.
@[export: 'vinix_linuxkpi_network_close_finish']
fn network_close_finish(epoch u64) bool {
	if !network_wait_allowed() { return false }
	network_port_lock.acquire()
	if network_port.epoch != epoch || network_port.phase != .closing
		|| network_port.count != 0 || network_port.tx_running || network_port.io_running != 0 {
		network_port_lock.release()
		return false
	}
	stats := network_packets.stats()
	if stats.live_packets != 0 || stats.pins != 0 || !network_scheduler.empty() {
		network_port_lock.release()
		return false
	}
	if !network_scheduler.end_epoch(epoch) {
		network_port_lock.release()
		return false
	}
	network_port.phase = .finishing
	network_port_lock.release()
	inet.detach_owned(inet.driver_linuxkpi)
	network_port_lock.acquire()
	network_port.ops = NetworkOps{}
	network_port.phase = .idle
	network_port_lock.release()
	network_notify()
	return true
}

@[export: 'vinix_linuxkpi_network_failed']
fn network_failed(epoch u64) bool {
	network_port_lock.acquire()
	defer { network_port_lock.release() }
	return network_port.epoch != epoch || network_port.phase == .idle || network_port.fault
}

fn network_packet_handle(epoch u64, slot u32, generation u64) networkcore.PacketHandle {
	return networkcore.PacketHandle{slot: int(slot), generation: generation, epoch: epoch}
}

@[export: 'vinix_linuxkpi_network_packet_capacity']
fn network_packet_capacity() u32 {
	return u32(networkcore.packet_storage_size)
}

@[export: 'vinix_linuxkpi_network_packet_allocate']
fn network_packet_allocate(epoch u64, kind u32, headroom u32, slot &u32, generation &u64) voidptr {
	if kind > 1 || slot == unsafe { nil } || generation == unsafe { nil } { return unsafe { nil } }
	h := network_packets.allocate(epoch, if kind == 0 { networkcore.PacketKind.tx } else {
		networkcore.PacketKind.rx
	}, headroom) or { return unsafe { nil } }
	view := network_packets.view(h) or {
		network_packets.release(h)
		return unsafe { nil }
	}
	unsafe {
		*slot = u32(h.slot)
		*generation = h.generation
	}
	return view.storage
}

@[export: 'vinix_linuxkpi_network_packet_span']
fn network_packet_span(epoch u64, slot u32, generation u64, offset u32, length u32) bool {
	return network_packets.set_span(network_packet_handle(epoch, slot, generation), offset, length)
}

@[export: 'vinix_linuxkpi_network_packet_retain']
fn network_packet_retain(epoch u64, slot u32, generation u64) bool {
	return network_packets.retain(network_packet_handle(epoch, slot, generation))
}

@[export: 'vinix_linuxkpi_network_packet_release']
fn network_packet_release(epoch u64, slot u32, generation u64) bool {
	released := network_packets.release(network_packet_handle(epoch, slot, generation))
	if released { network_notify() }
	return released
}

fn network_rx_input(_ voidptr, epoch u64, data &u8, length u32) bool {
	network_port_lock.acquire()
	if network_port.epoch != epoch || network_port.phase != .attached || network_port.fault {
		network_port_lock.release()
		return false
	}
	network_port.io_running++
	network_port_lock.release()
	accepted := inet.receive_owned(inet.driver_linuxkpi, data, u64(length))
	network_port_lock.acquire()
	network_port.io_running--
	network_port_lock.release()
	network_notify()
	return accepted
}

// The original skb owns its backing independently. Take/consume one temporary
// hold here; the facade always consumes its original skb after this returns.
// offset includes the Ethernet header pulled by the original eth_type_trans.
@[export: 'vinix_linuxkpi_network_packet_input']
fn network_packet_input(epoch u64, slot u32, generation u64, offset u32, length u32) bool {
	h := network_packet_handle(epoch, slot, generation)
	view := network_packets.view(h) or { return false }
	if view.kind != .rx || !network_packets.set_span(h, offset, length)
		|| !network_packets.retain(h) { return false }
	result := network_packets.receive(h, epoch, networkcore.RxBackend{input: network_rx_input})
	if result == .rejected { network_packets.release(h) }
	if result == .contract_error { network_fault(epoch) }
	network_notify()
	return result == .delivered
}

fn network_napi_poll(context voidptr, budget int) int {
	entry := unsafe { &NetworkNapi(context) }
	return int(entry.poll(entry.original, i32(budget)))
}

fn network_napi_publish(context voidptr, state u64) {
	entry := unsafe { &NetworkNapi(context) }
	// This callback is store-only; it runs under the core's IRQ-safe gate.
	entry.publish(entry.original, state)
}

fn network_napi_handle(epoch u64, slot u32, generation u64) networkcore.NapiHandle {
	return networkcore.NapiHandle{slot: int(slot), generation: generation, epoch: epoch}
}

// poll has the exact Linux int32(void *, int32) callback ABI. publish is an
// original-record release-store shim; it must not perform other operations.
@[export: 'vinix_linuxkpi_network_napi_add']
fn network_napi_add(epoch u64, original voidptr, poll voidptr, publish voidptr,
	weight i32, flags u64, slot &u32, generation &u64) bool {
	if original == unsafe { nil } || poll == unsafe { nil } || publish == unsafe { nil }
		|| slot == unsafe { nil } || generation == unsafe { nil } { return false }
	network_port_lock.acquire()
	defer { network_port_lock.release() }
	if network_port.epoch != epoch || network_port.phase == .idle
		|| network_port.phase == .closing || network_port.phase == .finishing { return false }
	mut free_slot := -1
	for i in 0 .. networkcore.napi_slots {
		if network_napis[i].used && network_napis[i].original == original { return false }
		if !network_napis[i].used && free_slot < 0 { free_slot = i }
	}
	if free_slot < 0 { return false }
	mut entry := unsafe { &network_napis[free_slot] }
	entry.original = original
	entry.poll = unsafe { NetworkPoll(poll) }
	entry.publish = unsafe { NetworkPublish(publish) }
	entry.used = true
	h := network_scheduler.add(epoch, networkcore.NapiBinding{
		context: entry
		poll: network_napi_poll
		publish: network_napi_publish
	}, int(weight), flags) or {
		unsafe { *entry = NetworkNapi{} }
		return false
	}
	entry.handle = h
	unsafe {
		*slot = u32(h.slot)
		*generation = h.generation
	}
	return true
}

@[export: 'vinix_linuxkpi_network_napi_enable']
fn network_napi_enable(epoch u64, slot u32, generation u64) bool {
	return network_scheduler.enable(network_napi_handle(epoch, slot, generation))
}

@[export: 'vinix_linuxkpi_network_napi_prepare']
fn network_napi_prepare(epoch u64, slot u32, generation u64) bool {
	return network_scheduler.prepare(network_napi_handle(epoch, slot, generation))
}

@[export: 'vinix_linuxkpi_network_napi_enqueue']
fn network_napi_enqueue(epoch u64, slot u32, generation u64) bool {
	return network_scheduler.enqueue(network_napi_handle(epoch, slot, generation))
}

@[export: 'vinix_linuxkpi_network_napi_complete']
fn network_napi_complete(epoch u64, slot u32, generation u64, work_done i32) bool {
	return network_scheduler.complete(network_napi_handle(epoch, slot, generation), int(work_done))
}

@[export: 'vinix_linuxkpi_network_napi_disable']
fn network_napi_disable(epoch u64, slot u32, generation u64) bool {
	if !network_wait_allowed() { return false }
	h := network_napi_handle(epoch, slot, generation)
	if !network_scheduler.disable_begin(h) { return false }
	for {
		event_generation := event.generation(mut network_event)
		if network_scheduler.disable_finish(h) { return true }
		network_scheduler.state(h) or { return false }
		event.await_one_from_generation(mut network_event, true, event_generation) or {}
	}
	return false
}

@[export: 'vinix_linuxkpi_network_napi_synchronize']
fn network_napi_synchronize(epoch u64, slot u32, generation u64) bool {
	if !network_wait_allowed() { return false }
	h := network_napi_handle(epoch, slot, generation)
	for {
		event_generation := event.generation(mut network_event)
		state := network_scheduler.state(h) or { return false }
		// napi_synchronize is for enabled NAPI after IRQ masking, not a
		// substitute for enable or a second disable of a disabled instance.
		if (state & networkcore.napi_npsvc) != 0 { return false }
		if network_scheduler.quiescent(h) { return true }
		event.await_one_from_generation(mut network_event, true, event_generation) or {}
	}
	return false
}

@[export: 'vinix_linuxkpi_network_napi_remove']
fn network_napi_remove(epoch u64, slot u32, generation u64) bool {
	h := network_napi_handle(epoch, slot, generation)
	network_port_lock.acquire()
	defer { network_port_lock.release() }
	for i in 0 .. networkcore.napi_slots {
		mut entry := unsafe { &network_napis[i] }
		if !entry.used || entry.handle.slot != h.slot || entry.handle.generation != h.generation
			|| entry.handle.epoch != h.epoch { continue }
		if !network_scheduler.remove(h) { return false }
		unsafe { *entry = NetworkNapi{} }
		return true
	}
	return false
}
