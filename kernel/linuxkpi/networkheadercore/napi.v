// SPDX-License-Identifier: GPL-2.0-only
@[has_globals]
@[translated]
module networkheadercore

#include "linuxkpi_network_net_v_contract.h"

struct NapiBinding {
mut:
	record &C.napi_struct = unsafe { nil }
	epoch u64
	slot u32
	generation u64
}
__global (
	network_napi_guard C.spinlock_t
	network_napi_bindings [16]NapiBinding
)
fn C.vinix_linuxkpi_network_napi_add(u64, voidptr, voidptr, voidptr, i32, u64, &u32, &u64) bool
fn C.vinix_linuxkpi_network_napi_enable(u64, u32, u64) bool
fn C.vinix_linuxkpi_network_napi_prepare(u64, u32, u64) bool
fn C.vinix_linuxkpi_network_napi_enqueue(u64, u32, u64) bool
fn C.vinix_linuxkpi_network_napi_complete(u64, u32, u64, i32) bool
fn C.vinix_linuxkpi_network_napi_disable(u64, u32, u64) bool
fn C.vinix_linuxkpi_network_napi_synchronize(u64, u32, u64) bool
fn C.vinix_linuxkpi_network_napi_remove(u64, u32, u64) bool

fn napi_enter() uint { return C.vkp_spin_lock_irqsave(unsafe { &network_napi_guard }) }
fn napi_leave(flags uint) { C.vkp_spin_unlock_irqrestore(unsafe { &network_napi_guard }, flags) }

fn napi_binding(napi &C.napi_struct) ?NapiBinding {
	flags := napi_enter()
	defer { napi_leave(flags) }
	for i in 0 .. 16 {
		if unsafe { network_napi_bindings[i].record } == napi && napi != unsafe { nil } {
			return unsafe { network_napi_bindings[i] }
		}
	}
	return none
}

fn napi_poll_original(context voidptr, budget i32) i32 {
	napi := unsafe { &C.napi_struct(context) }
	return napi.poll(napi, budget)
}

fn napi_publish_original(context voidptr, state u64) {
	napi := unsafe { &C.napi_struct(context) }
	unsafe { C.__atomic_store_n(&napi.state, uint(state), 3) }
}

@[export: 'netif_napi_add_weight']
pub fn netif_napi_add_weight(dev &C.net_device, napi &C.napi_struct,
	poll fn (&C.napi_struct, i32) i32, weight i32) {
	epoch := network_netdev_epoch(dev)
	if dev == unsafe { nil } || napi == unsafe { nil } || poll == unsafe { nil } || epoch == 0 {
		network_netdev_error(dev, -22)
		return
	}
	flags := napi_enter()
	mut index := -1
	for i in 0 .. 16 {
		if unsafe { network_napi_bindings[i].record } == napi { napi_leave(flags); network_netdev_error(dev, -16); return }
		if index < 0 && unsafe { network_napi_bindings[i].record } == unsafe { nil } { index = i }
	}
	if index < 0 { napi_leave(flags); network_netdev_error(dev, -28); return }
	// Preserve original records, initialized exactly for the supported
	// non-busy-poll/non-GRO profile. Every state writer routes through native.
	unsafe {
		napi.dev = dev
		napi.poll = poll
		napi.weight = weight
		napi.defer_hard_irqs_count = 0
		napi.gro_bitmask = 0
		napi.list_owner = -1
		napi.skb = nil
		napi.rx_count = 0
		napi.thread = nil
	}
	net_list_init(&napi.poll_list)
	net_list_init(&napi.rx_list)
	net_list_init(&napi.dev_list)
	for i in 0 .. 8 {
		net_list_init(unsafe { &napi.gro_hash[i].list })
		unsafe { napi.gro_hash[i].count = 0 }
	}
	slot_out := unsafe { &u32(C.vinix_stack_alloc(sizeof(u32))) }
	generation_out := unsafe { &u64(C.vinix_stack_alloc(sizeof(u64))) }
	unsafe { *slot_out = 0; *generation_out = 0 }
	ok := C.vinix_linuxkpi_network_napi_add(epoch, napi, voidptr(napi_poll_original),
		voidptr(napi_publish_original), weight, u64(napi.state & 32), slot_out, generation_out)
	slot := unsafe { *slot_out }
	generation := unsafe { *generation_out }
	if !ok { napi_leave(flags); network_netdev_error(dev, -12); return }
	unsafe { network_napi_bindings[index] = NapiBinding{record: napi, epoch: epoch, slot: slot, generation: generation} }
	net_list_add_tail(&napi.dev_list, &dev.napi_list)
	napi_leave(flags)
}

@[export: 'napi_enable']
pub fn napi_enable(napi &C.napi_struct) {
	binding := napi_binding(napi) or { net_require(false); return }
	net_require(C.vinix_linuxkpi_network_napi_enable(binding.epoch, binding.slot, binding.generation))
}

@[export: 'napi_schedule_prep']
pub fn napi_schedule_prep(napi &C.napi_struct) bool {
	binding := napi_binding(napi) or { return false }
	return C.vinix_linuxkpi_network_napi_prepare(binding.epoch, binding.slot, binding.generation)
}

@[export: '__napi_schedule']
pub fn napi_schedule(napi &C.napi_struct) {
	binding := napi_binding(napi) or { net_require(false); return }
	net_require(C.vinix_linuxkpi_network_napi_enqueue(binding.epoch, binding.slot, binding.generation))
}

@[export: '__napi_schedule_irqoff']
pub fn napi_schedule_irqoff(napi &C.napi_struct) { napi_schedule(napi) }

@[export: 'napi_complete_done']
pub fn napi_complete_done(napi &C.napi_struct, work_done i32) bool {
	binding := napi_binding(napi) or { return false }
	return C.vinix_linuxkpi_network_napi_complete(binding.epoch, binding.slot, binding.generation, work_done)
}

@[export: 'napi_disable']
pub fn napi_disable(napi &C.napi_struct) {
	binding := napi_binding(napi) or { net_require(false); return }
	net_require(C.vinix_linuxkpi_network_napi_disable(binding.epoch, binding.slot, binding.generation))
}

@[export: 'vinix_linuxkpi_napi_synchronize']
pub fn napi_synchronize(napi_value C.vnn_const_napi_ptr) {
	mut napi := unsafe { &C.napi_struct(nil) }
	unsafe { C.memcpy(&napi, &napi_value, sizeof(voidptr)) }
	binding := napi_binding(napi) or { net_require(false); return }
	net_require(C.vinix_linuxkpi_network_napi_synchronize(binding.epoch, binding.slot, binding.generation))
}

fn napi_remove_checked(napi &C.napi_struct) bool {
	flags := napi_enter()
	defer { napi_leave(flags) }
	for i in 0 .. 16 {
		entry := unsafe { network_napi_bindings[i] }
		if entry.record != napi || napi == unsafe { nil } { continue }
		if !C.vinix_linuxkpi_network_napi_remove(entry.epoch, entry.slot, entry.generation) { return false }
		net_list_remove(&napi.dev_list)
		unsafe { network_napi_bindings[i] = NapiBinding{} }
		return true
	}
	// Linux's __netif_napi_del is idempotent after LISTED has cleared.
	return napi != unsafe { nil } && (napi.state & 16) == 0
}

@[export: '__netif_napi_del']
pub fn netif_napi_del(napi &C.napi_struct) {
	if napi != unsafe { nil } && !napi_remove_checked(napi) { network_netdev_error(napi.dev, -16) }
}

fn network_remove_napis(dev &C.net_device) bool {
	for {
		flags := napi_enter()
		mut found := unsafe { &C.napi_struct(nil) }
		for i in 0 .. 16 {
			if unsafe { network_napi_bindings[i].record } != unsafe { nil }
				&& unsafe { network_napi_bindings[i].record.dev } == dev {
				found = unsafe { network_napi_bindings[i].record }
				break
			}
		}
		napi_leave(flags)
		if found == unsafe { nil } { return true }
		if !napi_remove_checked(found) { return false }
	}
	return false
}
