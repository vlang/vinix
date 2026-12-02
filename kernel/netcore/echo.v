// SPDX-License-Identifier: GPL-2.0-only
@[translated]
module netcore

// A ping datagram uses a raw PCB internally. The otherwise unused raw local
// port stores its echo identifier in network byte order. Zero marks a raw
// socket. The network lock protects identifiers and all PCB operations.
__global echo_ids [2][1024]u64

fn C.vinix_net_random_uniform(upper_bound u32) u32

fn echo_id_used(family int, id u16) bool {
	return echo_ids[family][id >> 6] & (u64(1) << (id & 63)) != 0
}

fn set_echo_id(family int, id u16, used bool) {
	bit := u64(1) << (id & 63)
	if used {
		echo_ids[family][id >> 6] |= bit
	} else {
		echo_ids[family][id >> 6] &= ~bit
	}
}

@[export: 'vinix_socket_new_echo']
fn vinix_socket_new_echo(family i32, protocol i32) &Vinix_socket {
	unsafe {
		index := int(family == 10)
		mut id := u16(1 + C.vinix_net_random_uniform(65535))
		for id == 0 || echo_id_used(index, id) {
			id++
		}
		socket := vinix_socket_new_family(vinix_net_raw, protocol, family)
		if socket != nil {
			set_echo_id(index, id, true)
			socket.last_local_port = C.lwip_htons(id)
		}
		return socket
	}
}

@[export: 'vinix_socket_free_inet']
fn vinix_socket_free_inet(socket &Vinix_socket) {
	unsafe {
		if socket.raw != nil && socket.last_local_port != 0 {
			set_echo_id(int(socket.family == 10), C.lwip_htons(socket.last_local_port), false)
		}
	}
	vinix_socket_free(socket)
}

@[export: 'vinix_socket_bind_echo']
fn vinix_socket_bind_echo(socket &Vinix_socket, endpoint &C.vinix_net_endpoint) i32 {
	unsafe {
		if endpoint.port == 0 || endpoint.port == socket.last_local_port {
			return vinix_socket_bind_endpoint(socket, endpoint)
		}
		family := int(socket.family == 10)
		id := C.lwip_htons(endpoint.port)
		if echo_id_used(family, id) { return 98 } // EADDRINUSE
		result := vinix_socket_bind_endpoint(socket, endpoint)
		if result == 0 {
			set_echo_id(family, C.lwip_htons(socket.last_local_port), false)
			set_echo_id(family, id, true)
			socket.last_local_port = endpoint.port
		}
		return result
	}
}

@[export: 'vinix_socket_echo_port']
fn vinix_socket_echo_port(socket &Vinix_socket) u16 {
	return unsafe { socket.last_local_port }
}

fn echo_reply(socket &Vinix_socket, p &C.pbuf, offset u16, ipv6 bool) bool {
	kind := if ipv6 { u8(129) } else { u8(0) }
	id := unsafe { C.lwip_htons(socket.last_local_port) }
	return C.pbuf_get_at(p, offset) == kind && C.pbuf_get_at(p, offset + 1) == 0
		&& C.pbuf_get_at(p, offset + 4) == u8(id >> 8)
		&& C.pbuf_get_at(p, offset + 5) == u8(id)
}

fn echo_checksum_valid(p &C.pbuf, source &C.ip_addr, ipv6 bool) bool {
	unsafe {
		if ipv6 {
			return C.ip6_chksum_pseudo(p, ipproto_icmpv6, p.tot_len, &source.u_addr.ip6,
				&C.ip_data.current_iphdr_dest.u_addr.ip6) == 0
		}
		return C.inet_chksum(p.payload, p.tot_len) == 0
	}
}

fn prepare_echo_request(socket &Vinix_socket, p &C.pbuf, ipv6 bool) bool {
	unsafe {
		header := &u8(p.payload)
		if header[0] != (if ipv6 { u8(128) } else { u8(8) }) || header[1] != 0 {
			return false
		}
		*&u16(header + 4) = socket.last_local_port
		if !ipv6 {
			*&u16(header + 2) = 0
			*&u16(header + 2) = C.inet_chksum(p.payload, p.tot_len)
		}
		return true
	}
}
