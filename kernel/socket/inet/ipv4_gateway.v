// SPDX-License-Identifier: GPL-2.0-or-later
@[has_globals]
module inet

import errno
import ipv4profile
import krandom
import netcore
import security
import usercopy

// Vinix socket ioctls in Linux's interface-private range. Both arguments use
// fixed-width fields. IPv4 values have the same layout as in sockaddr_in.
const siocgipv4gateway = u64(0x89f0)
const siocsipv4gateway = u64(0x89f1)

struct IPv4GatewayState {
mut:
	boot     [16]u8
	link     u64
	revision u64
	index    u32
	address  u32
	mask     u32
	gateway  u32
	mac      [8]u8
}

struct IPv4GatewayChange {
	expected IPv4GatewayState
	gateway  u32
	reserved u32
}

__global (
	ipv4_gateway_boot [16]u8
	ipv4_gateway_identified = false
	ipv4_gateway_revision = u64(0)
)

fn initialise_ipv4_gateway_identity() {
	// The token distinguishes boots in reviewed requests and is public.
	ipv4_gateway_identified = krandom.fill(unsafe { &ipv4_gateway_boot[0] }, 16, true)
}

// The caller holds net_lock, which also serializes driver attachment, lwIP
// state changes and packet processing.
fn read_ipv4_gateway_locked() ?IPv4GatewayState {
	mut snapshot := IPv4GatewayState{
		boot:     ipv4_gateway_boot
		link:     netcore.epoch()
		revision: ipv4_gateway_revision
		index:    2
	}
	mut mtu := u32(0)
	if boot_ipv4_dhcp || !ipv4_gateway_identified
		|| unsafe { C.vinix_net_link(&snapshot.mac[0], &mtu) } == 0
		|| unsafe { C.vinix_net_config(&snapshot.address, &snapshot.mask, &snapshot.gateway, nil) } == 0 {
		errno.set(errno.eopnotsupp)
		return none
	}
	return snapshot
}

fn gateway_host_order(ip u32) u32 {
	return (ip << 24) | ((ip & 0xff00) << 8) | ((ip >> 8) & 0xff00) | (ip >> 24)
}

fn change_ipv4_gateway(change &IPv4GatewayChange) ?int {
	net_lock.acquire()
	defer { net_lock.release() }
	current := read_ipv4_gateway_locked()?
	if current != change.expected {
		errno.set(errno.eagain)
		return none
	}
	if change.reserved != 0 || current.gateway == change.gateway
		|| !ipv4profile.valid_gateway(gateway_host_order(current.address), gateway_host_order(current.mask), gateway_host_order(change.gateway)) {
		errno.set(errno.einval)
		return none
	}
	netcore.set_live_ipv4_gateway(change.gateway)
	ipv4_gateway_revision++
	return 0
}

fn ipv4_gateway_ioctl(request u64, argp voidptr) ?int {
	if !in_initial_network_namespace() {
		if request == siocsipv4gateway {
			security.event(security.event_policy, true, 0, security.network_ipv4_gateway_set)
		}
		errno.set(errno.eperm)
		return none
	}
	if request == siocsipv4gateway {
		if !security.permitted(security.network_ipv4_gateway_set) {
			errno.set(errno.eperm)
			return none
		}
		mut change := IPv4GatewayChange{}
		if !usercopy.copy_from_user(unsafe { &change }, u64(argp), sizeof(IPv4GatewayChange)) {
			errno.set(errno.efault)
			return none
		}
		return change_ipv4_gateway(unsafe { &change })
	}
	net_lock.acquire()
	snapshot := read_ipv4_gateway_locked() or {
		net_lock.release()
		return none
	}
	net_lock.release()
	if !usercopy.copy_to_user(u64(argp), unsafe { &snapshot }, sizeof(IPv4GatewayState)) {
		errno.set(errno.efault)
		return none
	}
	return 0
}
