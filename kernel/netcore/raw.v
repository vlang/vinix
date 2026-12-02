// SPDX-License-Identifier: GPL-2.0-only
@[translated]
module netcore

import livepatch

#include <lwip/raw.h>

struct C.raw_pcb {
mut:
	local_ip      C.ip_addr
	remote_ip     C.ip_addr
	ttl           u8
	flags         u8
	mcast_ifindex u8
	mcast_ttl     u8
	chksum_offset u16
	chksum_reqd   u8
}

@[typedef]
struct C.raw_recv_fn {}

type RawReceive = fn (voidptr, &C.raw_pcb, &C.pbuf, &C.ip_addr) u8

fn C.raw_new_ip_type(family u8, protocol u8) &C.raw_pcb
fn C.raw_remove(pcb &C.raw_pcb)
fn C.raw_bind(pcb &C.raw_pcb, address &C.ip_addr) Err_t
fn C.raw_connect(pcb &C.raw_pcb, address &C.ip_addr) Err_t
fn C.raw_sendto(pcb &C.raw_pcb, p &C.pbuf, address &C.ip_addr) Err_t
fn C.raw_recv(pcb &C.raw_pcb, callback C.raw_recv_fn, argument voidptr)
fn C.pbuf_get_at(p &C.pbuf, offset u16) u8
fn C.ip6_chksum_pseudo(p &C.pbuf, protocol u8, length u16, source &C.ip6_addr, destination &C.ip6_addr) u16

const vinix_net_raw = 3
const ipproto_icmp = 1
const ipproto_icmpv6 = 58

fn install_raw_socket(socket &Vinix_socket, family i32, protocol i32) bool {
	unsafe {
		ipv6 := family == 10
		ip_type := if ipv6 {
			Lwip_ip_addr_type.ipaddr_type_v6
		} else {
			Lwip_ip_addr_type.ipaddr_type_v4
		}
		pcb := C.raw_new_ip_type(u8(ip_type), u8(protocol))
		if pcb == nil { return false }
		socket.raw = pcb
		if ipv6 {
			socket.v6only = 1
			pcb.chksum_offset = 2
			pcb.chksum_reqd = 1
		}
		callback := RawReceive(raw_received)
		// lwIP declares the source address const. The callback only reads it.
		mut native := C.raw_recv_fn{}
		C.memcpy(&native, &callback, sizeof(RawReceive))
		C.raw_recv(pcb, native, voidptr(socket))
		return true
	}
}

fn raw_received(arg voidptr, _ &C.raw_pcb, p &C.pbuf, source &C.ip_addr) u8 {
	unsafe {
		socket := &Vinix_socket(arg)
		if socket.read_shutdown { return 0 }
		ipv6 := socket.protocol == ipproto_icmpv6
		header := C.ip_data.current_ip_header_tot_len
		if header > p.tot_len || p.tot_len - header < 8 { return 0 }
		echo := socket.last_local_port != 0
		if echo && !echo_reply(socket, p, header, ipv6) { return 0 }
		if ipv6 {
			kind := C.pbuf_get_at(p, header)
			if socket.icmp6_filter[kind >> 5] & (u32(1) << (kind & 31)) != 0 { return 0 }
		}
		// Only IPv4 raw receivers get the IP header.
		// The original pbuf still belongs to lwIP, which adjusts its headers
		// and may modify it in place to send an echo reply.
		offset := if ipv6 || echo { header } else { u16(0) }
		length := p.tot_len - offset
		copy := C.pbuf_alloc(i32(Pbuf_layer.pbuf_raw_tx), length, i32(Pbuf_type.pbuf_ram))
		if copy == nil { return 0 }
		if C.pbuf_copy_partial(p, copy.payload, length, offset) != length
			|| (echo && !echo_checksum_valid(copy, source, ipv6))
			|| queue_packet(socket, copy, source, 0, 0) == 0 {
			C.pbuf_free(copy)
		} else if ipv6 || echo {
			socket.rx_tail.hoplimit = C.pbuf_get_at(p, if ipv6 { u16(7) } else { u16(8) })
		}
		return 0
	}
}

fn raw_send_ip(socket &Vinix_socket, data voidptr, length uint, address &C.ip_addr, has_address i32) i32 {
	unsafe {
		if has_address == 0 && socket.connected == 0 { return -89 }
		ipv6 := socket.protocol == ipproto_icmpv6
		if length < 8 { return -22 }
		if length > uint(if ipv6 { 65535 - 40 } else { 65535 - 20 }) || length > uint(socket.send_limit) {
			return -90
		}
		p := C.pbuf_alloc(i32(Pbuf_layer.pbuf_ip), u16(length), i32(Pbuf_type.pbuf_ram))
		if p == nil { return -12 }
		defer { C.pbuf_free(p) }
		if C.pbuf_take(p, data, u16(length)) != 0 { return -12 }
		if socket.last_local_port != 0 {
			if !prepare_echo_request(socket, p, ipv6) { return -22 }
			if !livepatch.allow_echo(u32(length), ipv6) { return -1 }
		}
		pcb := socket.raw
		if ipv6 {
			// lwIP sums the whole payload, including the previous checksum.
			C.memset(voidptr(uint(p.payload) + 2), 0, 2)
		}
		pcb.ttl = u8(if ipv6 { socket.hops6 } else { socket.hops4 })
		pcb.mcast_ttl = u8(if ipv6 { socket.multicast_hops6 } else { socket.multicast_hops4 })
		iface := interface_index(if ipv6 { socket.multicast_if6 } else { socket.multicast_if4 })
		pcb.mcast_ifindex = if iface != nil { iface.num + 1 } else { u8(0) }
		loopback := if ipv6 { socket.multicast_loop6 } else { socket.multicast_loop4 }
		multicast_loop_flag := u8(C.RAW_FLAGS_MULTICAST_LOOP)
		pcb.flags &= ~multicast_loop_flag
		if loopback != 0 { pcb.flags |= multicast_loop_flag }
		result := C.raw_sendto(pcb, p, if has_address != 0 { address } else { &pcb.remote_ip })
		if result != 0 { return -linux_error(result) }
		C.netif_poll_all()
		return i32(length)
	}
}

@[export: 'vinix_socket_receive_hoplimit']
fn vinix_socket_receive_hoplimit(socket &Vinix_socket) i32 {
	return unsafe {
		if (socket.protocol == ipproto_icmpv6 || (socket.raw != nil && socket.last_local_port != 0))
			&& socket.rx_head != nil {
			i32(socket.rx_head.hoplimit)
		} else {
			-1
		}
	}
}

@[export: 'vinix_socket_icmp6_filter']
fn vinix_socket_icmp6_filter(socket &Vinix_socket, filter voidptr, set i32) {
	unsafe {
		if set != 0 {
			C.memcpy(&socket.icmp6_filter[0], filter, sizeof(socket.icmp6_filter))
		} else {
			C.memcpy(filter, &socket.icmp6_filter[0], sizeof(socket.icmp6_filter))
		}
	}
}
