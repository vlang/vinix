// SPDX-License-Identifier: GPL-2.0-only
// C interop FIELD VIEWS only: all storage/layout/sizeof comes from the
// authentic Linux headers included by the contract. No Linux record is
// redeclared or generated in C by these views.
@[translated]
module networkheadercore

#include "linuxkpi_network_net_v_contract.h"

@[typedef]
struct C.vnn_drop_reason {}
@[typedef]
struct C.vnn_gro_result {}
@[typedef]
struct C.vnn_features {}
@[typedef]
struct C.vnn_const_char_ptr {}
@[typedef]
struct C.vnn_const_void_ptr {}
@[typedef]
struct C.vnn_const_napi_ptr {}
@[typedef]
struct C.refcount_t {}
@[typedef]
struct C.atomic_t {}

struct C.list_head {
mut:
	next &C.list_head
	prev &C.list_head
}
struct C.rb_node {
mut:
	__rb_parent_color uint
	rb_right &C.rb_node
	rb_left &C.rb_node
}
struct C.rb_root {
mut:
	rb_node &C.rb_node
}

struct C.sk_buff {
mut:
	next &C.sk_buff
	prev &C.sk_buff
	dev &C.net_device
	sk voidptr
	destructor fn (&C.sk_buff)
	_skb_refdst uint
	len u32
	data_len u32
	mac_len u16
	hdr_len u16
	queue_mapping u16
	cloned u8
	head_frag u8
	pfmemalloc u8
	pkt_type u8
	ip_summed u8
	protocol u16
	vlan_all u32
	mac_header u16
	network_header u16
	transport_header u16
	tail u32
	end u32
	head &u8
	data &u8
	truesize u32
	users C.refcount_t
}
struct C.skb_shared_info {
mut:
	flags u8
	meta_len u8
	nr_frags u8
	tx_flags u8
	gso_size u16
	gso_segs u16
	frag_list &C.sk_buff
	dataref C.atomic_t
}
struct C.skb_shared_hwtstamps {}
struct C.mutex {}

struct C.gro_list {
mut:
	list C.list_head
	count i32
}

struct C.napi_struct {
mut:
	poll_list C.list_head
	state uint
	weight i32
	defer_hard_irqs_count i32
	gro_bitmask uint
	gro_hash [8]C.gro_list
	poll fn (&C.napi_struct, i32) i32
	list_owner i32
	dev &C.net_device
	skb &C.sk_buff
	rx_list C.list_head
	rx_count i32
	napi_id u32
	thread voidptr
	dev_list C.list_head
}

struct C.netdev_hw_addr {
mut:
	list C.list_head
	node C.rb_node
	addr [32]u8
	@type u8
	global_use bool
	sync_cnt i32
	refcount i32
	synced i32
}
struct C.netdev_hw_addr_list {
mut:
	list C.list_head
	count i32
	tree C.rb_root
}
struct C.netdev_queue {
mut:
	dev &C.net_device
	state uint
	_xmit_lock C.spinlock_t
	xmit_lock_owner i32
	trans_start uint
}
struct C.netdev_rx_queue {
mut:
	dev &C.net_device
}
struct C.net_device_ops {
	ndo_init fn (&C.net_device) i32
	ndo_uninit fn (&C.net_device)
	ndo_open fn (&C.net_device) i32
	ndo_stop fn (&C.net_device) i32
	ndo_start_xmit fn (&C.sk_buff, &C.net_device) i32
	ndo_set_features fn (&C.net_device, C.vnn_features) i32
	ndo_validate_addr fn (&C.net_device) i32
	ndo_get_stats64 fn (&C.net_device, &C.rtnl_link_stats64)
	ndo_get_stats fn (&C.net_device) &C.net_device_stats
}
struct C.net_device {
mut:
	name [16]char
	state uint
	dev_list C.list_head
	napi_list C.list_head
	unreg_list C.list_head
	close_list C.list_head
	ptype_all C.list_head
	ptype_specific C.list_head
	todo_list C.list_head
	link_watch_list C.list_head
	net_notifier_list C.list_head
	flags u32
	netdev_ops &C.net_device_ops
	stats C.net_device_stats
	core_stats voidptr
	ifindex i32
	hard_header_len u16
	mtu u32
	features C.vnn_features
	hw_features C.vnn_features
	wanted_features C.vnn_features
	vlan_features C.vnn_features
	hw_enc_features C.vnn_features
	mpls_features C.vnn_features
	gso_partial_features C.vnn_features
	min_mtu u32
	max_mtu u32
	@type u16
	min_header_len u8
	name_assign_type u8
	addr_len u8
	addr_assign_type u8
	perm_addr [32]u8
	dev_addr &u8
	dev_addr_shadow [32]u8
	broadcast [32]u8
	carrier_up_count C.atomic_t
	carrier_down_count C.atomic_t
	addr_list_lock C.spinlock_t
	uc C.netdev_hw_addr_list
	mc C.netdev_hw_addr_list
	dev_addrs C.netdev_hw_addr_list
	_rx &C.netdev_rx_queue
	num_rx_queues u32
	real_num_rx_queues u32
	_tx &C.netdev_queue
	num_tx_queues u32
	real_num_tx_queues u32
	tx_queue_len u32
	tx_global_lock C.spinlock_t
	gro_flush_timeout uint
	napi_defer_hard_irqs i32
	threaded u32
	reg_state u32
	dev_refcnt C.refcount_t
	priv_destructor fn (&C.net_device)
	dev C.device
}

fn C.memset(voidptr, i32, uint) voidptr
fn C.kmalloc(uint, u32) voidptr
fn C.kzalloc(uint, u32) voidptr
fn C.kfree(voidptr)
fn C.SKB_DATA_ALIGN(uint) uint
fn C.refcount_set(&C.refcount_t, i32)
fn C.refcount_read(&C.refcount_t) i32
fn C.skb_unref(&C.sk_buff) bool
fn C.atomic_inc(&C.atomic_t)
fn C.__mutex_init(&C.mutex, &char, voidptr)
fn C.mutex_trylock(&C.mutex) i32
fn C.mutex_lock(&C.mutex)
fn C.mutex_unlock(&C.mutex)
fn C.mutex_is_locked(&C.mutex) bool
fn C.skb_shinfo(&C.sk_buff) &C.skb_shared_info
fn C.skb_reserve(&C.sk_buff, i32)
fn C.skb_reset_mac_header(&C.sk_buff)
fn C.skb_pull_inline(&C.sk_buff, u32) voidptr
fn C.netif_device_present(&C.net_device) bool
fn C.netif_running(&C.net_device) bool
fn C.netif_carrier_ok(&C.net_device) bool
fn C.netif_xmit_stopped(&C.netdev_queue) bool
fn C.netif_trans_update(&C.net_device)
fn C.netif_start_queue(&C.net_device)
fn C.netif_stop_queue(&C.net_device)
fn C.set_bit(uint, &uint)
fn C.clear_bit(uint, &uint)
fn C.test_bit(uint, &uint) bool
fn C.test_and_set_bit(uint, &uint) bool
fn C.test_and_clear_bit(uint, &uint) bool
fn C.__atomic_store_n(&uint, uint, i32)
fn C.vinix_linuxkpi_bug(&char, i32)

@[c_extern]
__global C.NET_SKB_PAD u32
@[c_extern]
__global C.NET_IP_ALIGN u32

fn net_require(condition bool) {
	if !condition { C.vinix_linuxkpi_bug(c'linuxkpi network ownership', 0) }
}

fn net_list_init(head &C.list_head) {
	unsafe { head.next = head; head.prev = head }
}

fn net_list_add_tail(node &C.list_head, head &C.list_head) {
	unsafe {
		node.prev = head.prev
		node.next = head
		head.prev.next = node
		head.prev = node
	}
}

fn net_list_remove(node &C.list_head) {
	unsafe {
		node.prev.next = node.next
		node.next.prev = node.prev
	}
	net_list_init(node)
}

fn net_opaque_pointer(value C.vnn_const_void_ptr) voidptr {
	mut pointer := unsafe { voidptr(nil) }
	unsafe { C.memcpy(&pointer, &value, sizeof(voidptr)) }
	return pointer
}
