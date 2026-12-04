// SPDX-License-Identifier: GPL-2.0-only
// Linear original Linux skb records backed by the native bounded packet pool.
// skb->users and original inline operations remain authoritative.
@[has_globals]
@[translated]
module networkheadercore

#include "linuxkpi_network_net_v_contract.h"

struct SkbBinding {
mut:
	skb &C.sk_buff = unsafe { nil }
	epoch u64
	generation u64
}
__global (
	network_skb_guard C.spinlock_t
	network_skbs [512]SkbBinding
)

fn C.vinix_linuxkpi_network_packet_capacity() u32
fn C.vinix_linuxkpi_network_packet_allocate(u64, u32, u32, &u32, &u64) voidptr
fn C.vinix_linuxkpi_network_packet_release(u64, u32, u64) bool
fn C.vinix_linuxkpi_network_packet_input(u64, u32, u64, u32, u32) bool

fn skb_enter() uint { return C.vkp_spin_lock_irqsave(unsafe { &network_skb_guard }) }
fn skb_leave(flags uint) { C.vkp_spin_unlock_irqrestore(unsafe { &network_skb_guard }, flags) }

fn skb_binding_index(skb &C.sk_buff) int {
	for i in 0 .. 512 {
		if unsafe { network_skbs[i].skb } == skb { return i }
	}
	return -1
}

fn skb_span_valid(skb &C.sk_buff) bool {
	if skb == unsafe { nil } || skb.head == unsafe { nil } || skb.data == unsafe { nil }
		|| skb.data_len != 0 || skb.cloned != 0 || skb.head_frag != 0 { return false }
	base := uint(skb.head)
	data := uint(skb.data)
	if data < base || data - base > uint(skb.end) { return false }
	offset := u32(data - base)
	return skb.tail >= offset && skb.tail <= skb.end && skb.len == skb.tail - offset
}

fn skb_metadata(epoch u64, slot u32, generation u64, base voidptr, capacity u32,
	offset u32, length u32, gfp u32) &C.sk_buff {
	shared_bytes := u32(C.SKB_DATA_ALIGN(sizeof(C.skb_shared_info)))
	if slot >= 512 || epoch == 0 || generation == 0 || base == unsafe { nil }
		|| capacity < shared_bytes || offset > capacity - shared_bytes
		|| length > capacity - shared_bytes - offset { return unsafe { nil } }
	skb := unsafe { &C.sk_buff(C.kmalloc(sizeof(C.sk_buff), gfp)) }
	if skb == unsafe { nil } { return unsafe { nil } }
	unsafe {
		C.memset(skb, 0, sizeof(C.sk_buff))
		skb.head = &u8(base)
		skb.data = &u8(base) + offset
		skb.tail = offset + length
		skb.end = capacity - shared_bytes
		skb.len = length
		skb.mac_header = u16(0xffff)
		skb.transport_header = u16(0xffff)
		skb.truesize = capacity + u32(C.SKB_DATA_ALIGN(sizeof(C.sk_buff)))
		C.refcount_set(&skb.users, 1)
		info := C.skb_shinfo(skb)
		C.memset(info, 0, sizeof(C.skb_shared_info))
		C.atomic_set(&info.dataref, 1)
	}
	flags := skb_enter()
	if unsafe { network_skbs[slot].skb } != unsafe { nil } {
		skb_leave(flags)
		C.kfree(skb)
		return unsafe { nil }
	}
	unsafe { network_skbs[slot] = SkbBinding{skb: skb, epoch: epoch, generation: generation} }
	skb_leave(flags)
	return skb
}

fn skb_allocate(epoch u64, size u32, gfp u32, kind u32) &C.sk_buff {
	capacity := C.vinix_linuxkpi_network_packet_capacity()
	shared_bytes := u32(C.SKB_DATA_ALIGN(sizeof(C.skb_shared_info)))
	if epoch == 0 || shared_bytes > capacity || size > capacity - shared_bytes { return unsafe { nil } }
	slot_out := unsafe { &u32(C.vinix_stack_alloc(sizeof(u32))) }
	generation_out := unsafe { &u64(C.vinix_stack_alloc(sizeof(u64))) }
	unsafe { *slot_out = 0; *generation_out = 0 }
	base := C.vinix_linuxkpi_network_packet_allocate(epoch, kind, 0, slot_out, generation_out)
	slot := unsafe { *slot_out }
	generation := unsafe { *generation_out }
	if base == unsafe { nil } { return unsafe { nil } }
	skb := skb_metadata(epoch, slot, generation, base, capacity, 0, 0, gfp)
	if skb == unsafe { nil } { net_require(C.vinix_linuxkpi_network_packet_release(epoch, slot, generation)) }
	return skb
}

@[export: '__alloc_skb']
pub fn alloc_skb(size u32, gfp u32, flags i32, node i32) &C.sk_buff {
	// No fclone/shared/page-fragment allocation is advertised by this profile.
	if flags < 0 || (flags & ~i32(2 | 4)) != 0 || node < -1 || node > 0 {
		return unsafe { nil }
	}
	return skb_allocate(network_active_epoch(), size, gfp, if (flags & (2 | 4)) != 0 { u32(1) } else { u32(0) })
}

@[export: '__netdev_alloc_skb']
pub fn netdev_alloc_skb(dev &C.net_device, length u32, gfp u32) &C.sk_buff {
	if length > ~u32(0) - C.NET_SKB_PAD { return unsafe { nil } }
	skb := skb_allocate(network_netdev_epoch(dev), length + C.NET_SKB_PAD, gfp, 1)
	if skb != unsafe { nil } {
		unsafe { skb.dev = dev }
		C.skb_reserve(skb, i32(C.NET_SKB_PAD))
	}
	return skb
}

@[export: '__napi_alloc_skb']
pub fn napi_alloc_skb(napi &C.napi_struct, length u32, gfp u32) &C.sk_buff {
	if napi == unsafe { nil } || length > ~u32(0) - C.NET_IP_ALIGN { return unsafe { nil } }
	skb := netdev_alloc_skb(napi.dev, length + C.NET_IP_ALIGN, gfp)
	if skb != unsafe { nil } { C.skb_reserve(skb, i32(C.NET_IP_ALIGN)) }
	return skb
}

fn skb_destroy(skb &C.sk_buff, decrement bool) {
	if skb == unsafe { nil } { return }
	flags := skb_enter()
	index := skb_binding_index(skb)
	if index < 0 { skb_leave(flags); net_require(false); return }
	if decrement && !C.skb_unref(skb) { skb_leave(flags); return }
	if !decrement { net_require(C.refcount_read(&skb.users) <= 1) }
	entry := unsafe { network_skbs[index] }
	// This binding never creates socket/dst/fragment owners. Preserve a
	// genuine destructor when present, but do not silently leak a foreign
	// state object or free an unsupported shared/page allocation.
	net_require(skb.data_len == 0 && skb.cloned == 0 && skb.head_frag == 0
		&& skb._skb_refdst == 0 && C.skb_shinfo(skb).nr_frags == 0
		&& C.skb_shinfo(skb).frag_list == unsafe { nil })
	destructor := skb.destructor
	unsafe { network_skbs[index] = SkbBinding{} }
	skb_leave(flags)
	if destructor != unsafe { nil } { destructor(skb) }
	C.kfree(skb)
	net_require(C.vinix_linuxkpi_network_packet_release(entry.epoch, u32(index), entry.generation))
}

@[export: 'kfree_skb_reason']
pub fn kfree_skb_reason(skb &C.sk_buff, _ C.vnn_drop_reason) { skb_destroy(skb, true) }
@[export: 'dev_kfree_skb_irq_reason']
pub fn dev_kfree_skb_irq_reason(skb &C.sk_buff, _ C.vnn_drop_reason) { skb_destroy(skb, true) }
@[export: 'dev_kfree_skb_any_reason']
pub fn dev_kfree_skb_any_reason(skb &C.sk_buff, _ C.vnn_drop_reason) { skb_destroy(skb, true) }
@[export: '__napi_kfree_skb']
pub fn napi_kfree_skb(skb &C.sk_buff, _ C.vnn_drop_reason) { skb_destroy(skb, true) }
@[export: 'napi_consume_skb']
pub fn napi_consume_skb(skb &C.sk_buff, _ i32) { skb_destroy(skb, true) }
@[export: '__kfree_skb']
pub fn kfree_skb_final(skb &C.sk_buff) { skb_destroy(skb, false) }
@[export: '__consume_stateless_skb']
pub fn consume_stateless_skb(skb &C.sk_buff) { skb_destroy(skb, false) }

@[export: 'skb_put']
pub fn skb_put(skb &C.sk_buff, length u32) voidptr {
	net_require(skb_span_valid(skb) && length <= skb.end - skb.tail)
	tail := unsafe { skb.head + skb.tail }
	unsafe { skb.tail += length; skb.len += length }
	return tail
}

@[export: 'skb_trim']
pub fn skb_trim(skb &C.sk_buff, length u32) {
	net_require(skb_span_valid(skb))
	if length >= skb.len { return }
	unsafe { skb.tail = u32(uint(skb.data) - uint(skb.head)) + length; skb.len = length }
}

@[export: '___pskb_trim']
pub fn pskb_trim(skb &C.sk_buff, length u32) i32 {
	if !skb_span_valid(skb) { return -95 }
	skb_trim(skb, length)
	return 0
}

@[export: '__skb_pad']
pub fn skb_pad(skb &C.sk_buff, pad i32, free_on_error bool) i32 {
	if pad < 0 || !skb_span_valid(skb) || C.refcount_read(&skb.users) != 1
		|| u32(pad) > skb.end - skb.tail {
		if free_on_error { skb_destroy(skb, true) }
		return -12
	}
	unsafe { C.memset(skb.head + skb.tail, 0, uint(pad)) }
	return 0
}

@[export: '__pskb_pull_tail']
pub fn pskb_pull_tail(skb &C.sk_buff, delta i32) voidptr {
	if delta == 0 && skb_span_valid(skb) { return unsafe { skb.head + skb.tail } }
	return unsafe { nil }
}

@[export: 'pskb_expand_head']
pub fn pskb_expand_head(skb &C.sk_buff, head i32, tail i32, _ u32) i32 {
	if head == 0 && tail == 0 && skb_span_valid(skb)
		&& C.refcount_read(&skb.users) == 1 { return 0 }
	return -95
}

@[export: 'skb_clone']
pub fn skb_clone(_ &C.sk_buff, _ u32) &C.sk_buff { return unsafe { nil } }

fn network_skb_find(epoch u64, slot u32, generation u64) &C.sk_buff {
	if slot >= 512 { return unsafe { nil } }
	flags := skb_enter()
	entry := unsafe { network_skbs[slot] }
	skb_leave(flags)
	if entry.epoch != epoch || entry.generation != generation { return unsafe { nil } }
	return entry.skb
}

// Native queued TX -> original skb. The caller owns the supplied backing
// throughout construction; false retains it without an original record.
fn network_skb_create(context voidptr, epoch u64, slot u32, generation u64,
	base voidptr, capacity u32, offset u32, length u32) bool {
	dev := network_context_device(context)
	if dev == unsafe { nil } || epoch != network_netdev_epoch(dev) { return false }
	skb := skb_metadata(epoch, slot, generation, base, capacity, offset, length, C.GFP_ATOMIC)
	if skb == unsafe { nil } { return false }
	unsafe {
		skb.dev = dev
		skb.mac_header = u16(offset)
		skb.mac_len = 14
		skb.network_header = u16(offset + 14)
		if length >= 14 { C.memcpy(&skb.protocol, skb.data + 12, 2) }
	}
	return true
}

fn network_skb_discard(_ voidptr, epoch u64, slot u32, generation u64) {
	skb := network_skb_find(epoch, slot, generation)
	net_require(skb != unsafe { nil })
	skb_destroy(skb, true)
}

fn network_receive_skb(napi &C.napi_struct, skb &C.sk_buff) bool {
	mut accepted := false
	if skb_span_valid(skb) && skb.vlan_all == 0 && skb.mac_header != u16(0xffff) {
		flags := skb_enter()
		index := skb_binding_index(skb)
		mut entry := SkbBinding{}
		if index >= 0 { entry = unsafe { network_skbs[index] } }
		skb_leave(flags)
		epoch := network_netdev_epoch(napi.dev)
		if index >= 0 && entry.epoch == epoch && skb.dev == napi.dev && skb.mac_header <= skb.tail {
			accepted = C.vinix_linuxkpi_network_packet_input(epoch, u32(index), entry.generation,
				u32(skb.mac_header), skb.tail - u32(skb.mac_header))
		}
	}
	skb_destroy(skb, true)
	return accepted
}

@[export: 'napi_gro_receive']
pub fn napi_gro_receive(napi &C.napi_struct, skb &C.sk_buff) C.vnn_gro_result {
	mut result := C.vnn_gro_result{}
	value := if napi != unsafe { nil } && network_receive_skb(napi, skb) { u32(3) } else { u32(4) }
	if napi == unsafe { nil } { skb_destroy(skb, true) }
	unsafe { C.memcpy(&result, &value, 4) }
	return result
}

@[export: 'eth_type_trans']
pub fn eth_type_trans(skb &C.sk_buff, dev &C.net_device) u16 {
	if dev == unsafe { nil } || !skb_span_valid(skb) || skb.len < 14 { return 0 }
	header := skb.data
	unsafe { skb.dev = dev; skb.mac_len = 14; skb.pkt_type = 0 }
	C.skb_reset_mac_header(skb)
	C.skb_pull_inline(skb, 14)
	mut broadcast := true
	mut local := true
	for i in 0 .. 6 {
		if unsafe { header[i] } != 0xff { broadcast = false }
		if unsafe { header[i] != dev.dev_addr[i] } { local = false }
	}
	unsafe {
		if broadcast { skb.pkt_type = 1 }
		else if (header[0] & 1) != 0 { skb.pkt_type = 2 }
		else if !local { skb.pkt_type = 3 }
	}
	protocol := unsafe { (u16(header[12]) << 8) | u16(header[13]) }
	mut result := u16(0)
	if protocol >= 0x0600 {
		unsafe { C.memcpy(&result, header + 12, 2) }
		return result
	}
	// Linux distinguishes raw 802.3 IPX from an 802.2 LLC frame.
	raw_ipx := skb.len >= 2 && unsafe { skb.data[0] == 0xff && skb.data[1] == 0xff }
	return if raw_ipx { u16(0x0100) } else { u16(0x0400) }
}

@[export: 'skb_tstamp_tx']
pub fn skb_tstamp_tx(skb &C.sk_buff, _ &C.skb_shared_hwtstamps) {
	// Original Linux ignores timestamp delivery when no socket owns the
	// packet. This profile never creates socket-associated native packets.
	if skb == unsafe { nil } || skb.sk == unsafe { nil } { return }
	// Socket error queues are unsupported and never advertised.
	C.WARN_ON_ONCE(true)
}
