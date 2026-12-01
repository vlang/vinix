// SPDX-License-Identifier: GPL-2.0-or-later
module airdrop

import crypto.rand
import os
import time

const discovery_query = 'VXAD1?'
const discovery_reply = 'VXAD1!'
const discovery_token_size = 16
const device_name_limit = 63
const max_peers = 24
pub const port = u16(43182)

pub struct Peer {
pub:
	name string
	ip   string
}

pub fn device_name() string {
	hostname := os.hostname() or { return 'Vinix AirDrop' }
	defer { unsafe { hostname.free() } }
	mut name := []u8{cap: device_name_limit}
	defer { unsafe { name.free() } }
	for ch in hostname {
		if name.len == device_name_limit {
			break
		}
		name << if ch >= 32 && ch <= 126 { ch } else { u8(`-`) }
	}
	return if name.len == 0 { 'Vinix AirDrop' } else { name.bytestr() }
}

fn search(target string, port_number u16, decisions chan bool) ![]Peer {
	dest := address(target, port_number)!
	fd := socket(C.SOCK_DGRAM)!
	defer { C.close(fd) }
	if !socket_option(fd, C.SO_BROADCAST) {
		return error('Could not enable nearby discovery.')
	}
	token := rand.bytes(discovery_token_size)!
	defer { unsafe { token.free() } }
	mut query := []u8{cap: discovery_query.len + discovery_token_size}
	defer { unsafe { query.free() } }
	for ch in discovery_query {
		query << ch
	}
	query << token
	if C.sendto(fd, query.data, uint(query.len), 0, unsafe { voidptr(&dest) }, sizeof(C.sockaddr_in)) != query.len {
		return error('Could not search the local network on port ${port_number} (${os.posix_get_error_msg(C.errno)}).')
	}
	mut peers := []Peer{cap: max_peers}
	mut packet := [128]u8{}
	deadline := time.ticks() + 900
	for !decisions.closed && time.ticks() < deadline && peers.len < max_peers {
		if !poll_socket(fd, C.POLLIN, 80)! {
			continue
		}
		mut peer := C.sockaddr_in{}
		mut len := u32(sizeof(C.sockaddr_in))
		n := unsafe { C.recvfrom(fd, &packet[0], sizeof(packet), 0, voidptr(&peer), &len) }
		prefix_size := discovery_reply.len + discovery_token_size
		if n <= prefix_size || n > prefix_size + device_name_limit || peer.sin_port != C.htons(port_number) {
			continue
		}
		data := unsafe { (&packet[0]).vbytes(int(n)) }
		if unsafe { data[..discovery_reply.len].bytestr() } != discovery_reply
			|| unsafe { data[discovery_reply.len..prefix_size] } != token {
			continue
		}
		name := unsafe { data[prefix_size..] }
		if name.any(it < 32 || it > 126) {
			continue
		}
		ip := ip_string(&peer)
		if ip == '' || peers.any(it.ip == ip) {
			unsafe { ip.free() }
			continue
		}
		peers << Peer{ name: name.bytestr(), ip: ip }
	}
	return peers
}

fn advertise(fd int, name string) {
	mut peer := C.sockaddr_in{}
	mut len := u32(sizeof(C.sockaddr_in))
	mut packet := [128]u8{}
	n := unsafe { C.recvfrom(fd, &packet[0], sizeof(packet), 0, voidptr(&peer), &len) }
	if n != discovery_query.len + discovery_token_size {
		return
	}
	// A stack-backed view keeps the periodic receive loop allocation-free.
	if unsafe { tos(&packet[0], discovery_query.len) } != discovery_query {
		return
	}
	mut out := [128]u8{}
	for i, ch in discovery_reply {
		out[i] = ch
	}
	for i in discovery_reply.len .. int(n) {
		out[i] = packet[i]
	}
	for i, ch in name {
		out[int(n) + i] = ch
	}
	unsafe { C.sendto(fd, &out[0], uint(int(n) + name.len), 0, voidptr(&peer), len) }
}
