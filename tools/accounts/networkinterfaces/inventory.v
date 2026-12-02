// SPDX-License-Identifier: GPL-2.0-or-later
module networkinterfaces

import encoding.binary
import net

pub struct Inventory {
pub:
	version    int = 1
	interfaces []Interface
}

pub struct Interface {
pub:
	index            u32
	name             string
	link_type        u16
	admin_up         bool
	lower_up         bool
	operstate        string
	mtu              u32
	hardware_address string
pub mut:
	addresses []Address
}

pub struct Address {
pub:
	family  string
	address string
	prefix  u8
	scope   u8
	flags   u32
}

// The supported Vinix architectures use the little-endian Linux rtnetlink ABI.
const rtm_newlink = u16(16)
const rtm_newaddr = u16(20)
const nlmsg_done = u16(3)
const nlm_f_dump_intr = u16(0x10)

struct Dump {
mut:
	messages [][]u8
	done     bool
}

fn aligned(length int) int {
	return (length + 3) & ~3
}

fn (mut response Dump) parse(reply []u8, kind u16, sequence u32) ! {
	for offset := 0; offset < reply.len; {
		if response.done || reply.len - offset < 16 {
			return error('unexpected data in the interface dump')
		}
		length := int(binary.little_endian_u32_at(reply, offset))
		if length < 16 || aligned(length) > reply.len - offset {
			return error('invalid interface dump message length')
		}
		if binary.little_endian_u32_at(reply, offset + 8) != sequence {
			return error('unexpected interface dump sequence')
		}
		flags := binary.little_endian_u16_at(reply, offset + 6)
		if flags & nlm_f_dump_intr != 0 {
			return error('the network interfaces changed during the dump. Run the command again.')
		}
		body := reply[offset + 16..offset + length]
		match binary.little_endian_u16_at(reply, offset + 4) {
			kind { response.messages << body.clone() }
			nlmsg_done {
				if body.len > 0 && (body.len < 4 || binary.little_endian_u32(body) != 0) {
					return error('the kernel could not finish the interface dump')
				}
				response.done = true
			}
			else { return error('the kernel did not return the requested interface dump') }
		}
		offset += aligned(length)
	}
}

fn attributes(data []u8) !map[u16][]u8 {
	mut attrs := map[u16][]u8{}
	for offset := 0; offset < data.len; {
		if data.len - offset < 4 { return error('short interface attribute') }
		length := int(binary.little_endian_u16_at(data, offset))
		if length < 4 || aligned(length) > data.len - offset {
			return error('invalid interface attribute length')
		}
		kind := binary.little_endian_u16_at(data, offset + 2)
		attrs[kind] = data[offset + 4..offset + length]
		offset += aligned(length)
	}
	return attrs
}

fn operstate(value []u8) string {
	if value.len != 1 { return 'unknown' }
	return match value[0] {
		1 { 'not-present' }
		2 { 'down' }
		3 { 'lower-layer-down' }
		4 { 'testing' }
		5 { 'dormant' }
		6 { 'up' }
		else { 'unknown' }
	}
}

fn decode_link(body []u8) !Interface {
	if body.len < 16 { return error('short link message') }
	attrs := attributes(body[16..])!
	name := attrs[3] // IFLA_IFNAME
	index := binary.little_endian_u32_at(body, 4)
	if index == 0 || name.len < 2 || name.len > 16 || name.last() != 0
		|| name[..name.len - 1].any(it < 0x21 || it > 0x7e) {
		return error('invalid network interface identity')
	}
	link_type := binary.little_endian_u16_at(body, 2)
	flags := binary.little_endian_u32_at(body, 8)
	mtu := attrs[4] // IFLA_MTU
	hardware := attrs[1] // IFLA_ADDRESS
	return Interface{
		index:            index
		name:             name[..name.len - 1].bytestr()
		link_type:        link_type
		admin_up:         flags & 1 != 0       // IFF_UP
		lower_up:         flags & 0x10000 != 0 // IFF_LOWER_UP
		operstate:        operstate(attrs[16]) // IFLA_OPERSTATE
		mtu:              if mtu.len == 4 { binary.little_endian_u32(mtu) } else { u32(0) }
		hardware_address: if link_type == 1 && hardware.len == 6 {
			hardware.map('${it:02x}').join(':')
		} else {
			''
		}
	}
}

fn decode_address(body []u8) !(u32, Address) {
	if body.len < 8 { return error('short address message') }
	attrs := attributes(body[8..])!
	local := attrs[2] or { attrs[1] } // IFA_LOCAL, then IFA_ADDRESS
	flags := attrs[8] // IFA_FLAGS supersedes the one-byte ifaddrmsg flags.
	index := binary.little_endian_u32_at(body, 4)
	ipv4 := body[0] == 2
	prefix := body[1]
	if (ipv4 && (prefix > 32 || local.len != 4)) || (!ipv4 && prefix > 128) {
		return error('invalid network interface address')
	}
	return index, Address{
		family:  if ipv4 { 'ipv4' } else { 'ipv6' }
		address: numeric_address(local, ipv4)!
		prefix:  prefix
		scope:   body[3]
		flags:   if flags.len == 4 { binary.little_endian_u32(flags) } else { u32(body[2]) }
	}
}

fn numeric_address(data []u8, ipv4 bool) !string {
	if ipv4 {
		if data.len != 4 { return error('invalid IPv4 address') }
		return data.map(it.str()).join('.')
	}
	return net.canonical_ipv6_from_bytes(data)
}

fn decode_inventory(links [][]u8, addresses [][]u8) !Inventory {
	mut interfaces := []Interface{cap: links.len}
	mut indices := map[u32]int{}
	for message in links {
		link := decode_link(message)!
		if link.index in indices { return error('duplicate network interface index') }
		indices[link.index] = interfaces.len
		interfaces << link
	}
	for message in addresses {
		if message.len < 8 { return error('short address message') }
		if message[0] !in [u8(2), 10]! { continue } // IPv4 and IPv6
		id, address := decode_address(message)!
		slot := indices[id] or {
			return error('the network interfaces changed during the dump. Run the command again.')
		}
		interfaces[slot].addresses << address
	}
	interfaces.sort(a.index < b.index)
	return Inventory{ interfaces: interfaces }
}
