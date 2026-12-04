// SPDX-License-Identifier: GPL-2.0-only
// Genuine Linux Ethernet net_device; native activation follows PCI probe.
@[has_globals]
@[translated]
module networkheadercore
#include "linuxkpi_network_net_v_contract.h"

type NetSetup = fn (&C.net_device)
type HardwareFence = fn (voidptr)
struct NetworkDevice {
mut:
	device &C.net_device = unsafe { nil }
	allocation voidptr
	tx_allocation voidptr
	rx_allocation voidptr
	address &C.netdev_hw_addr = unsafe { nil }
	epoch u64
	reserved bool
	registered bool
	initialized bool
	opened bool
	stopped bool
	stop_failed bool
	open_attempted bool
	open_failed bool
	closing bool
	private_destroyed bool
	retiring bool
	close_finished bool
	put_sent bool
	error i32
	fence_context voidptr
	fence HardwareFence = unsafe { nil }
}
struct NetworkRelease {
	device voidptr
	never_opened bool
	stopped bool
}
__global (
	network_device_guard C.spinlock_t
	network_device NetworkDevice
	network_rtnl C.mutex
	network_rtnl_ready bool
	network_last_released NetworkRelease
)
fn C.vinix_linuxkpi_network_begin(voidptr, voidptr, voidptr, voidptr, voidptr, voidptr) u64
fn C.vinix_linuxkpi_network_attach(u64, &u8) bool
fn C.vinix_linuxkpi_network_carrier(u64, bool) bool
fn C.vinix_linuxkpi_network_tx_wake(u64) bool
fn C.vinix_linuxkpi_network_close_begin(u64) bool
fn C.vinix_linuxkpi_network_tx_drain(u64) bool
fn C.vinix_linuxkpi_network_close_finish(u64) bool
fn C.vinix_linuxkpi_network_backing_drained(u64) bool
fn C.vinix_linuxkpi_network_failed(u64) bool

fn device_enter() uint { return C.vkp_spin_lock_irqsave(unsafe { &network_device_guard }) }
fn device_leave(flags uint) { C.vkp_spin_unlock_irqrestore(unsafe { &network_device_guard }, flags) }

@[export: 'rtnl_lock']
pub fn rtnl_lock() {
	flags := device_enter()
	if !network_rtnl_ready {
		C.__mutex_init(unsafe { &network_rtnl }, c'vinix-net-rtnl', unsafe { nil })
		network_rtnl_ready = true
	}
	device_leave(flags)
	C.mutex_lock(unsafe { &network_rtnl })
}
@[export: 'rtnl_unlock']
pub fn rtnl_unlock() {
	C.mutex_unlock(unsafe { &network_rtnl })
	epoch := network_active_epoch()
	if epoch != 0 { C.vinix_linuxkpi_network_tx_wake(epoch) }
}
@[export: 'rtnl_is_locked']
pub fn rtnl_is_locked() i32 {
	return if network_rtnl_ready && C.mutex_is_locked(unsafe { &network_rtnl }) { i32(1) } else { i32(0) }
}

fn network_active_epoch() u64 {
	flags := device_enter()
	defer { device_leave(flags) }
	return if network_device.device != unsafe { nil } && !network_device.retiring {
		network_device.epoch
	} else { u64(0) }
}
fn network_netdev_epoch(dev &C.net_device) u64 {
	flags := device_enter()
	defer { device_leave(flags) }
	return if dev != unsafe { nil } && network_device.device == dev { network_device.epoch } else { u64(0) }
}
fn network_netdev_error(dev &C.net_device, error i32) {
	flags := device_enter()
	if dev != unsafe { nil } && network_device.device == dev && network_device.error == 0 {
		network_device.error = error
	}
	device_leave(flags)
}
fn network_context_device(context voidptr) &C.net_device {
	if context != unsafe { voidptr(&network_device) } { return unsafe { nil } }
	return network_device.device
}
fn network_netdev_ready(context voidptr) bool {
	dev := network_context_device(context)
	return dev != unsafe { nil } && C.netif_device_present(dev) && C.netif_running(dev)
		&& C.netif_carrier_ok(dev) && dev._tx != unsafe { nil } && !C.netif_xmit_stopped(dev._tx)
}
fn network_netdev_submit(context voidptr, epoch u64, slot u32, generation u64) bool {
	dev := network_context_device(context)
	net_require(dev != unsafe { nil } && epoch == network_netdev_epoch(dev)
		&& dev.netdev_ops != unsafe { nil } && dev.netdev_ops.ndo_start_xmit != unsafe { nil })
	skb := network_skb_find(epoch, slot, generation)
	net_require(skb != unsafe { nil })
	// Native worker never sleeps for RTNL: close holds it while draining
	// TX. BUSY retains the same skb; external rtnl_unlock wakes the worker.
	if C.mutex_trylock(unsafe { &network_rtnl }) == 0 { return false }
	defer { C.mutex_unlock(unsafe { &network_rtnl }) }
	if !network_netdev_ready(context) { return false }
	result := dev.netdev_ops.ndo_start_xmit(skb, dev)
	if result == 0 { C.netif_trans_update(dev) }
	net_require(result == 0 || result == 16)
	return result == 0
}
fn network_netdev_fence(context voidptr) {
	net_require(context == unsafe { voidptr(&network_device) })
	flags := device_enter()
	callback := network_device.fence
	owner := network_device.fence_context
	network_device.error = -5
	device_leave(flags)
	net_require(callback != unsafe { nil })
	callback(owner)
}

fn init_address_list(list &C.netdev_hw_addr_list) {
	net_list_init(&list.list)
	unsafe { list.count = 0; list.tree.rb_node = nil }
}
@[export: 'ether_setup']
pub fn ether_setup(dev &C.net_device) {
	unsafe {
		dev.hard_header_len = 14
		dev.min_header_len = 14
		dev.mtu = 1500
		dev.min_mtu = 1500
		dev.max_mtu = 1500
		dev.@type = 1
		dev.addr_len = 6
		dev.tx_queue_len = 64
		dev.flags = 2 | 0x1000
		for i in 0 .. 6 { dev.broadcast[i] = 0xff }
	}
}


fn network_netdev_release(device &C.device) {
	flags := device_enter()
	dev := network_device.device
	net_require(dev != unsafe { nil } && device == unsafe { &dev.dev }
		&& network_device.retiring && network_device.close_finished && network_device.put_sent)
	allocation := network_device.allocation
	tx := network_device.tx_allocation
	rx := network_device.rx_allocation
	address := network_device.address
	quiesced := !network_device.opened && !network_device.stop_failed && !network_device.open_failed
	released := NetworkRelease{
		device: dev
		never_opened: quiesced && !network_device.open_attempted
		stopped: quiesced && network_device.stopped
	}
	device_leave(flags)
	// The singleton remains reserved until all genuine allocations are gone.
	C.kfree(address)
	C.kfree(tx)
	C.kfree(rx)
	C.kfree(allocation)
	finish_flags := device_enter()
	network_last_released = released
	network_device = NetworkDevice{}
	device_leave(finish_flags)
}

fn network_allocate_device(private_size i32, name &char, assign_type u8,
	setup NetSetup, txqs u32, rxqs u32) &C.net_device {
	if private_size < 0 || private_size > 65536 || txqs != 1 || rxqs != 1
		|| name == unsafe { nil } || setup == unsafe { nil } { return unsafe { nil } }
	mut name_length := 0
	for name_length < 16 && unsafe { name[name_length] } != 0 { name_length++ }
	if name_length == 0 || name_length == 16 { return unsafe { nil } }
	flags := device_enter()
	if network_device.reserved { device_leave(flags); return unsafe { nil } }
	network_device = NetworkDevice{reserved: true}
	device_leave(flags)
	size := ((sizeof(C.net_device) + 31) & ~uint(31)) + uint(private_size) + 63
	raw := C.kzalloc(size, C.GFP_KERNEL)
	tx_raw := C.kzalloc(sizeof(C.netdev_queue) + 63, C.GFP_KERNEL)
	rx_raw := C.kzalloc(sizeof(C.netdev_rx_queue) + 63, C.GFP_KERNEL)
	address := unsafe { &C.netdev_hw_addr(C.kzalloc(sizeof(C.netdev_hw_addr), C.GFP_KERNEL)) }
	if raw == unsafe { nil } || tx_raw == unsafe { nil } || rx_raw == unsafe { nil }
		|| address == unsafe { nil } {
		C.kfree(address)
		C.kfree(rx_raw)
		C.kfree(tx_raw)
		C.kfree(raw)
		failed_flags := device_enter()
		network_device = NetworkDevice{}
		device_leave(failed_flags)
		return unsafe { nil }
	}
	dev := unsafe { &C.net_device((uint(raw) + 63) & ~uint(63)) }
	tx := unsafe { &C.netdev_queue((uint(tx_raw) + 63) & ~uint(63)) }
	rx := unsafe { &C.netdev_rx_queue((uint(rx_raw) + 63) & ~uint(63)) }
	unsafe {
		dev._tx = tx
		dev._rx = rx
		dev.num_tx_queues = 1
		dev.real_num_tx_queues = 1
		dev.num_rx_queues = 1
		dev.real_num_rx_queues = 1
		tx.dev = dev
		tx.xmit_lock_owner = -1
		rx.dev = dev
		dev.name_assign_type = assign_type
		for i in 0 .. name_length { dev.name[i] = name[i] }
		dev.state = 2 | 4
		dev.reg_state = 0
		C.refcount_set(&dev.dev_refcnt, 1)
		C.atomic_set(&dev.carrier_up_count, 0)
		C.atomic_set(&dev.carrier_down_count, 0)
		C.spin_lock_init(&tx._xmit_lock)
		C.spin_lock_init(&dev.tx_global_lock)
		C.spin_lock_init(&dev.addr_list_lock)
	}
	net_list_init(&dev.dev_list)
	net_list_init(&dev.napi_list)
	net_list_init(&dev.unreg_list)
	net_list_init(&dev.close_list)
	net_list_init(&dev.ptype_all)
	net_list_init(&dev.ptype_specific)
	net_list_init(&dev.todo_list)
	net_list_init(&dev.link_watch_list)
	net_list_init(&dev.net_notifier_list)
	init_address_list(&dev.uc)
	init_address_list(&dev.mc)
	init_address_list(&dev.dev_addrs)
	net_list_init(&address.list)
	net_list_add_tail(&address.list, &dev.dev_addrs.list)
	unsafe {
		address.refcount = 1
		address.@type = 1
		address.node.__rb_parent_color = 1
		dev.dev_addrs.count = 1
		dev.dev_addrs.tree.rb_node = &address.node
		dev.dev_addr = &address.addr[0]
	}
	setup(dev)
	device_initialize(&dev.dev)
	unsafe {
		dev.dev.release = network_netdev_release
		dev.dev.init_name = &C.vnp_const_char(&dev.name[0])
	}
	publish_flags := device_enter()
	network_device.device = dev
	network_device.allocation = raw
	network_device.tx_allocation = tx_raw
	network_device.rx_allocation = rx_raw
	network_device.address = address
	device_leave(publish_flags)
	epoch := C.vinix_linuxkpi_network_begin(unsafe { &network_device },
		voidptr(network_skb_create), voidptr(network_netdev_ready),
		voidptr(network_netdev_submit), voidptr(network_skb_discard),
		voidptr(network_netdev_fence))
	epoch_flags := device_enter()
	network_device.epoch = epoch
	if epoch == 0 {
		network_device.retiring = true
		network_device.close_finished = true
		network_device.put_sent = true
	}
	device_leave(epoch_flags)
	if epoch == 0 { put_device(&dev.dev); return unsafe { nil } }
	return dev
}

@[export: 'alloc_netdev_mqs']
pub fn alloc_netdev_mqs(private_size i32, name_value C.vnn_const_char_ptr,
	assign_type u8, setup NetSetup, txqs u32, rxqs u32) &C.net_device {
	mut name := unsafe { &char(nil) }
	unsafe { C.memcpy(&name, &name_value, sizeof(voidptr)) }
	return network_allocate_device(private_size, name, assign_type, setup, txqs, rxqs)
}

@[export: 'alloc_etherdev_mqs']
pub fn alloc_etherdev_mqs(private_size i32, txqs u32, rxqs u32) &C.net_device {
	return network_allocate_device(private_size, c'eth%d', 0, ether_setup, txqs, rxqs)
}

@[export: 'dev_addr_mod']
pub fn dev_addr_mod(dev &C.net_device, offset u32, value C.vnn_const_void_ptr, length uint) {
	address := net_opaque_pointer(value)
	net_require(dev != unsafe { nil } && address != unsafe { nil } && offset <= 32
		&& length <= uint(32 - offset))
	flags := device_enter()
	net_require(network_device.device == dev && network_device.address != unsafe { nil })
	primary := network_device.address
	device_leave(flags)
	address_flags := C.vkp_spin_lock_irqsave(&dev.addr_list_lock)
	unsafe {
		C.memcpy(&primary.addr[0] + offset, address, length)
		C.memcpy(&dev.dev_addr_shadow[0] + offset, address, length)
	}
	C.vkp_spin_unlock_irqrestore(&dev.addr_list_lock, address_flags)
}

@[export: 'eth_validate_addr']
pub fn eth_validate_addr(dev &C.net_device) i32 {
	if dev == unsafe { nil } || dev.addr_len != 6 || dev.dev_addr == unsafe { nil }
		|| unsafe { (dev.dev_addr[0] & 1) != 0 } { return -99 }
	mut nonzero := false
	for i in 0 .. 6 { if unsafe { dev.dev_addr[i] } != 0 { nonzero = true } }
	return if nonzero { i32(0) } else { i32(-99) }
}

@[export: 'netif_tx_wake_queue']
pub fn netif_tx_wake_queue(queue &C.netdev_queue) {
	if queue == unsafe { nil } || queue.dev == unsafe { nil } { return }
	C.clear_bit(0, &queue.state)
	epoch := network_netdev_epoch(queue.dev)
	if epoch != 0 { C.vinix_linuxkpi_network_tx_wake(epoch) }
}

@[export: 'netif_carrier_on']
pub fn netif_carrier_on(dev &C.net_device) {
	if dev == unsafe { nil } { return }
	if C.test_and_clear_bit(2, &dev.state) { C.atomic_inc(&dev.carrier_up_count) }
	epoch := network_netdev_epoch(dev)
	if epoch != 0 { C.vinix_linuxkpi_network_carrier(epoch, true) }
}

@[export: 'netif_carrier_off']
pub fn netif_carrier_off(dev &C.net_device) {
	if dev == unsafe { nil } { return }
	if !C.test_and_set_bit(2, &dev.state) { C.atomic_inc(&dev.carrier_down_count) }
	epoch := network_netdev_epoch(dev)
	if epoch != 0 { C.vinix_linuxkpi_network_carrier(epoch, false) }
}

@[export: 'netif_device_detach']
pub fn netif_device_detach(dev &C.net_device) {
	if dev == unsafe { nil } { return }
	if C.test_and_clear_bit(1, &dev.state) && C.netif_running(dev) { C.netif_stop_queue(dev) }
}

@[export: 'netif_device_attach']
pub fn netif_device_attach(dev &C.net_device) {
	if dev == unsafe { nil } { return }
	if !C.test_and_set_bit(1, &dev.state) && C.netif_running(dev) { netif_tx_wake_queue(dev._tx) }
}

fn network_assign_name(dev &C.net_device) bool {
	mut name := [16]char{}
	mut source := 0
	mut destination := 0
	mut substituted := false
	for source < 16 && unsafe { dev.name[source] } != 0 {
		if destination >= 15 { return false }
		if unsafe { dev.name[source] } == char(37) {
			if substituted || source + 1 >= 16 || unsafe { dev.name[source + 1] } != char(100) { return false }
			unsafe { name[destination] = char(48) }
			source += 2
			substituted = true
		} else {
			unsafe { name[destination] = dev.name[source] }
			source++
		}
		destination++
	}
	if source == 16 || destination == 0 { return false }
	unsafe { C.memcpy(&dev.name[0], &name[0], 16) }
	return true
}

@[export: 'register_netdevice']
pub fn register_netdevice(dev &C.net_device) i32 {
	if dev == unsafe { nil } { return -22 }
	flags := device_enter()
	if network_device.device != dev || network_device.registered || network_device.retiring
		|| network_device.epoch == 0 {
		device_leave(flags)
		return -16
	}
	error := network_device.error
	device_leave(flags)
	if error != 0 { return error }
	if dev.mtu != 1500 || dev.addr_len != 6 || dev.num_tx_queues != 1 || dev.num_rx_queues != 1
		|| dev.netdev_ops == unsafe { nil } || dev.netdev_ops.ndo_open == unsafe { nil }
		|| dev.netdev_ops.ndo_stop == unsafe { nil } || dev.netdev_ops.ndo_start_xmit == unsafe { nil }
		|| !network_assign_name(dev) { return -95 }
	if dev.netdev_ops.ndo_init != unsafe { nil } {
		result := dev.netdev_ops.ndo_init(dev)
		if result != 0 { return result }
	}
	registered_flags := device_enter()
	network_device.registered = true
	network_device.initialized = true
	unsafe { dev.ifindex = 1; dev.reg_state = 1 }
	device_leave(registered_flags)
	return 0
}

@[export: 'register_netdev']
pub fn register_netdev(dev &C.net_device) i32 {
	rtnl_lock()
	defer { rtnl_unlock() }
	return register_netdevice(dev)
}

fn network_zero_features(dev &C.net_device) i32 {
	mut zero := C.vnn_features{}
	unsafe { C.memset(&zero, 0, sizeof(C.vnn_features)) }
	if dev.netdev_ops.ndo_set_features != unsafe { nil } {
		result := dev.netdev_ops.ndo_set_features(dev, zero)
		// Linux permits positive return when the driver applied the update.
		if result < 0 { return result }
	}
	unsafe {
		dev.features = zero
		dev.hw_features = zero
		dev.wanted_features = zero
		dev.vlan_features = zero
		dev.hw_enc_features = zero
		dev.mpls_features = zero
		dev.gso_partial_features = zero
		dev.mtu = 1500
		dev.min_mtu = 1500
		dev.max_mtu = 1500
		// inet owns software multicast membership; this bridge has no
		// per-group address notifications. Admit multicast for IPv6 ND
		// and joined groups, leaving destination filtering to inet.
		dev.flags |= u32(0x200) // IFF_ALLMULTI
	}
	return 0
}

// Close native admission before PCI remove without stopping the original
// driver. Its remove callback must cancel its own work before ndo_stop.
fn network_prepare_remove_locked(dev &C.net_device) bool {
	flags := device_enter()
	if dev == unsafe { nil } || network_device.device != dev || network_device.stop_failed
		|| network_device.open_failed {
		device_leave(flags)
		return false
	}
	if network_device.close_finished { device_leave(flags); return true }
	epoch := network_device.epoch
	closing := network_device.closing
	device_leave(flags)
	if epoch == 0 { return false }
	if !closing {
		// A native fault can already have moved this same epoch to closing.
		if !C.vinix_linuxkpi_network_close_begin(epoch) && !C.vinix_linuxkpi_network_failed(epoch) { return false }
	}
	closing_flags := device_enter()
	network_device.closing = true
	device_leave(closing_flags)
	return C.vinix_linuxkpi_network_tx_drain(epoch)
}

fn network_quiesce_locked(dev &C.net_device) bool {
	if !network_prepare_remove_locked(dev) { return false }
	flags := device_enter()
	if network_device.close_finished { device_leave(flags); return true }
	epoch := network_device.epoch
	opened := network_device.opened
	device_leave(flags)
	if opened {
		// Keep PRESENT set: e1000e's ndo_stop uses it to release the IRQ and
		// disable the hardware. START clears before stop as in dev_close.
		C.clear_bit(0, &dev.state)
		C.netif_stop_queue(dev)
		result := dev.netdev_ops.ndo_stop(dev)
		stop_flags := device_enter()
		if result != 0 {
			network_device.stop_failed = true
			network_device.error = result
			device_leave(stop_flags)
			return false
		}
		network_device.stopped = true
		network_device.opened = false
		unsafe { dev.flags &= ~u32(1) }
		device_leave(stop_flags)
	}
	return C.vinix_linuxkpi_network_backing_drained(epoch)
}

@[export: 'vinix_linuxkpi_network_device_open_failed']
pub fn network_device_open_failed(value voidptr) bool {
	flags := device_enter()
	defer { device_leave(flags) }
	return value != unsafe { nil } && value == voidptr(network_device.device) && network_device.open_failed
}


@[export: 'vinix_linuxkpi_network_device_activate']
pub fn network_device_activate(value voidptr, fence_context voidptr, fence_function voidptr) i32 {
	dev := unsafe { &C.net_device(value) }
	if dev == unsafe { nil } || fence_context == unsafe { nil } || fence_function == unsafe { nil } { return -22 }
	rtnl_lock()
	defer { rtnl_unlock() }
	flags := device_enter()
	if network_device.device != dev || !network_device.registered || network_device.open_attempted
		|| network_device.closing || network_device.retiring {
		device_leave(flags)
		return -16
	}
	network_device.fence_context = fence_context
	network_device.fence = unsafe { HardwareFence(fence_function) }
	error := network_device.error
	epoch := network_device.epoch
	device_leave(flags)
	if error != 0 { return error }
	if C.vinix_linuxkpi_network_failed(epoch) { return -5 }
	if eth_validate_addr(dev) != 0 { return -99 }
	features_result := network_zero_features(dev)
	if features_result != 0 { return features_result }
	attempt_flags := device_enter()
	network_device.open_attempted = true
	device_leave(attempt_flags)
	C.set_bit(0, &dev.state)
	result := dev.netdev_ops.ndo_open(dev)
	if result != 0 {
		C.clear_bit(0, &dev.state)
		failed_flags := device_enter()
		network_device.open_failed = true
		device_leave(failed_flags)
		return if result < 0 { result } else { i32(-5) }
	}
	opened_flags := device_enter()
	network_device.opened = true
	unsafe { dev.flags |= 1 }
	device_leave(opened_flags)
	mac := unsafe { &u8(C.vinix_stack_alloc(6)) }
	unsafe { C.memcpy(mac, dev.dev_addr, 6) }
	if !C.vinix_linuxkpi_network_attach(epoch, mac) {
		// Keep the successful open owned by original PCI remove, which
		// cancels driver work before unregister invokes the real ndo_stop.
		return -16
	}
	return 0
}

@[export: 'vinix_linuxkpi_network_device_prepare_remove']
pub fn network_device_prepare_remove(value voidptr) bool {
	rtnl_lock()
	defer { rtnl_unlock() }
	return network_prepare_remove_locked(unsafe { &C.net_device(value) })
}

@[export: 'vinix_linuxkpi_network_device_quiesce']
pub fn network_device_quiesce(value voidptr) bool {
	rtnl_lock()
	defer { rtnl_unlock() }
	return network_quiesce_locked(unsafe { &C.net_device(value) })
}

@[export: 'vinix_linuxkpi_network_device_drained']
pub fn network_device_drained(value voidptr) bool {
	flags := device_enter()
	if value == unsafe { nil } || voidptr(network_device.device) != value
		|| network_device.opened || network_device.stop_failed || network_device.open_failed {
		device_leave(flags)
		return false
	}
	epoch := network_device.epoch
	finished := network_device.close_finished
	closing := network_device.closing
	device_leave(flags)
	return finished || (closing && C.vinix_linuxkpi_network_backing_drained(epoch))
}

@[export: 'vinix_linuxkpi_network_device_released']
pub fn network_device_released(value voidptr) bool {
	flags := device_enter()
	defer { device_leave(flags) }
	// Original PCI remove may already have freed the device. Its retained
	// scalar record proves either no open attempt or a successful real stop.
	return value != unsafe { nil } && value == network_last_released.device
		&& value != voidptr(network_device.device)
		&& (network_last_released.never_opened || network_last_released.stopped)
}

fn network_unregister_locked(dev &C.net_device) bool {
	if !network_quiesce_locked(dev) { network_netdev_error(dev, -16); return false }
	flags := device_enter()
	registered := network_device.registered
	initialized := network_device.initialized
	network_device.registered = false
	network_device.initialized = false
	if registered { unsafe { dev.reg_state = 3 } }
	device_leave(flags)
	if initialized && dev.netdev_ops.ndo_uninit != unsafe { nil } { dev.netdev_ops.ndo_uninit(dev) }
	return true
}

@[export: 'unregister_netdevice_queue']
pub fn unregister_netdevice_queue(dev &C.net_device, list &C.list_head) {
	// The bounded single-port profile has no batch registration owner.
	if list != unsafe { nil } {
		network_netdev_error(dev, -95)
		C.vinix_linuxkpi_bug(c'linuxkpi unsupported netdev unregister list', 0)
		return
	}
	if !network_unregister_locked(dev) {
		// The void Linux API must not return into driver resource frees.
		C.vinix_linuxkpi_bug(c'linuxkpi netdev unregister failed', 0)
	}
}

@[export: 'unregister_netdev']
pub fn unregister_netdev(dev &C.net_device) {
	rtnl_lock()
	defer { rtnl_unlock() }
	if !network_unregister_locked(dev) {
		C.vinix_linuxkpi_bug(c'linuxkpi netdev unregister failed', 0)
	}
}

@[export: 'free_netdev']
pub fn free_netdev(dev &C.net_device) {
	if dev == unsafe { nil } { return }
	rtnl_lock()
	defer { rtnl_unlock() }
	flags := device_enter()
	if network_device.device != dev || network_device.put_sent {
		device_leave(flags)
		return
	}
	registered := network_device.registered
	device_leave(flags)
	// An owner must unregister successfully before its final reference is
	// dropped. Failed open/stop and retained references quarantine storage.
	if registered || !network_quiesce_locked(dev) || C.refcount_read(&dev.dev_refcnt) != 1 {
		network_netdev_error(dev, -16)
		return
	}
	if !network_remove_napis(dev) {
		network_netdev_error(dev, -16)
		return
	}
	epoch := network_netdev_epoch(dev)
	if !C.vinix_linuxkpi_network_close_finish(epoch) {
		network_netdev_error(dev, -16)
		return
	}
	retire_flags := device_enter()
	network_device.close_finished = true
	network_device.retiring = true
	destroy := !network_device.private_destroyed
	network_device.private_destroyed = true
	unsafe { dev.reg_state = 4 }
	device_leave(retire_flags)
	if destroy && dev.priv_destructor != unsafe { nil } { dev.priv_destructor(dev) }
	put_flags := device_enter()
	network_device.put_sent = true
	device_leave(put_flags)
	put_device(&dev.dev)
}

@[export: 'netif_set_real_num_tx_queues']
pub fn netif_set_real_num_tx_queues(dev &C.net_device, count u32) i32 {
	if dev == unsafe { nil } || count != 1 || dev.num_tx_queues != 1 { return -22 }
	unsafe { dev.real_num_tx_queues = 1 }
	return 0
}

@[export: 'netif_set_real_num_queues']
pub fn netif_set_real_num_queues(dev &C.net_device, tx u32, rx u32) i32 {
	if dev == unsafe { nil } || rx != 1 || dev.num_rx_queues != 1 { return -22 }
	result := netif_set_real_num_tx_queues(dev, tx)
	if result == 0 { unsafe { dev.real_num_rx_queues = 1 } }
	return result
}

@[export: 'passthru_features_check']
pub fn passthru_features_check(_ &C.sk_buff, _ &C.net_device, features C.vnn_features) C.vnn_features {
	return features
}

@[export: 'vinix_linuxkpi_netdev_xmit_more']
pub fn netdev_xmit_more() bool {
	// Each native callback submits one packet; no subsequent packet belongs
	// to this doorbell batch, even when the native software queue is nonempty.
	return false
}

