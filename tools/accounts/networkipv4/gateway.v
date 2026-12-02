// SPDX-License-Identifier: GPL-2.0-or-later
module networkipv4

import crypto.sha256
import math.bits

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

struct Profile {
	address u32
	prefix  int
	gateway u32
}

struct ProfileChange {
	expected GatewayState
	address  u32
	mask     u32
	gateway  u32
	reserved u32
}

fn dotted(ip u32) string {
	return '${u8(ip)}.${u8(ip >> 8)}.${u8(ip >> 16)}.${u8(ip >> 24)}'
}

fn parse_address(text string) !u32 {
	if text.len < 7 || text.len > 15 { return error('expected a canonical dotted IPv4 address') }
	parts := text.split('.')
	if parts.len != 4 { return error('expected a canonical dotted IPv4 address') }
	mut address := u32(0)
	for index, part in parts {
		value := part.u8()
		if part != value.str() { return error('expected a canonical dotted IPv4 address') }
		address |= u32(value) << (8 * index)
	}
	return address
}

fn (profile Profile) mask() u32 {
	return bits.reverse_bytes_32(~u32(0) << (32 - profile.prefix))
}

fn can_route_ipv4(address u32, mask u32, gateway u32) bool {
	network := address & mask
	broadcast := network | ~mask
	for ip in [address, gateway]! {
		first := u8(ip)
		if first == 0 || first == 127 || first >= 224 || ip & 0xffff == 0xfea9
			|| ip == network || ip == broadcast || ip & mask != network {
			return false
		}
	}
	return address != gateway && u32(127) & mask != network
}

fn parse_profile(text string) !Profile {
	if text.len < 17 || text.len > 34 { return error('expected ADDRESS/PREFIX,GATEWAY') }
	fields := text.split(',')
	if fields.len != 2 { return error('expected ADDRESS/PREFIX,GATEWAY') }
	attached := fields[0].split('/')
	if attached.len != 2 { return error('expected ADDRESS/PREFIX,GATEWAY') }
	prefix := attached[1].int()
	if prefix < 1 || prefix > 30 || prefix.str() != attached[1] {
		return error('expected a canonical IPv4 prefix from 1 through 30')
	}
	profile := Profile{parse_address(attached[0])!, prefix, parse_address(fields[1])!}
	if !can_route_ipv4(profile.address, profile.mask(), profile.gateway) {
		return error('the address and gateway must be different usable addresses on the same subnet')
	}
	return profile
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

fn (state GatewayState) profile_fingerprint(profile Profile) string {
	// Include the existing review's full identity binding and keep the two
	// command families distinct, even for a gateway-only profile change.
	return sha256.hexhash('vinix-ipv4-profile-v1\n${state.fingerprint(profile.gateway)}\n${profile.address}\n${profile.mask()}\n')
}

fn (state GatewayState) check_profile(profile Profile) ! {
	if profile.address == state.address && profile.mask() == state.mask && profile.gateway == state.gateway {
		return error('this IPv4 profile is already active')
	}
}

fn (state GatewayState) check(gateway u32) ! {
	if !can_route_ipv4(state.address, state.mask, gateway) {
		return error('the gateway must be a different usable address on the current subnet')
	}
	if gateway == state.gateway { return error('this gateway is already active') }
}
