// SPDX-License-Identifier: GPL-2.0-or-later
module networkipv4

import crypto.sha256

// Keep the fixed-width wire layout in sync with inet/ipv4_gateway.v.
struct GatewayState {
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

struct GatewayChange {
	expected GatewayState
	gateway  u32
	reserved u32
}

fn dotted(ip u32) string {
	return '${u8(ip)}.${u8(ip >> 8)}.${u8(ip >> 16)}.${u8(ip >> 24)}'
}

fn parse_gateway(text string) !u32 {
	if text.len < 7 || text.len > 15 { return error('expected a canonical dotted IPv4 gateway') }
	parts := text.split('.')
	if parts.len != 4 { return error('expected a canonical dotted IPv4 gateway') }
	mut address := u32(0)
	for index, part in parts {
		value := part.u8()
		if part != value.str() { return error('expected a canonical dotted IPv4 gateway') }
		address |= u32(value) << (8 * index)
	}
	return address
}

fn (state GatewayState) status_text() string {
	mut prefix := 0
	for bit in 0 .. 32 {
		prefix += int((state.mask >> bit) & 1)
	}
	return 'interface\teth0\nindex\t${state.index}\nmac\t${state.mac[..6].hex()}\naddress\t${dotted(state.address)}/${prefix}\ngateway\t${dotted(state.gateway)}\n'
}

fn (state GatewayState) fingerprint(gateway u32) string {
	return sha256.hexhash('vinix-ipv4-gateway-v1\n${state.boot[..].hex()}\n${state.link}\n${state.revision}\n${state.index}\n${state.mac[..].hex()}\n${state.address}\n${state.mask}\n${state.gateway}\n${gateway}\n')
}

fn (state GatewayState) check(gateway u32) ! {
	first := u8(gateway)
	network := state.address & state.mask
	if first == 0 || first == 127 || first >= 224 || gateway & 0xffff == 0xfea9
		|| gateway == state.address || gateway == network || gateway == (network | ~state.mask)
		|| gateway & state.mask != network {
		return error('the gateway must be a different usable address on the current subnet')
	}
	if gateway == state.gateway { return error('this gateway is already active') }
}
