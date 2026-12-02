// SPDX-License-Identifier: GPL-2.0-or-later
module networkinterfaces

import encoding.binary

pub struct RouteInventory {
pub:
	version    int = 1
	interfaces []RouteInterface
}

pub struct RouteInterface {
pub:
	index u32
	name  string
pub mut:
	routes []Route
}

pub struct Route {
pub:
	family           string
	destination      string
	prefix           u8
	gateway          string
	preferred_source string
	table            u32
	protocol         u8
	scope            u8
	metric           u32
}

const rtm_newroute = u16(24)
const rta_dst = u16(1)
const rta_src = u16(2)
const rta_iif = u16(3)
const rta_oif = u16(4)
const rta_gateway = u16(5)
const rta_priority = u16(6)
const rta_prefsrc = u16(7)
const rta_multipath = u16(9)
const rta_table = u16(15)
const rta_via = u16(18)
const rta_newdst = u16(19)
const rta_encap_type = u16(21)
const rta_encap = u16(22)
const rta_nh_id = u16(30)
const nla_type_mask = u16(0x3fff)

fn route_number(attrs map[u16][]u8, kind u16, fallback u32) !u32 {
	data := attrs[kind] or { return fallback }
	if data.len != 4 { return error('invalid numeric route attribute') }
	return binary.little_endian_u32(data)
}

fn route_address(attrs map[u16][]u8, kind u16, ipv4 bool) !string {
	data := attrs[kind] or { return '' }
	return numeric_address(data, ipv4)
}

// Index zero marks a route outside the single-interface destination inventory.
fn decode_route(body []u8) !(u32, Route) {
	if body.len < 12 { return error('short route message') }
	// Accept IPv4/IPv6 unicast routes without source or TOS selectors.
	if body[0] !in [u8(2), 10]! || body[7] != 1 || body[2] != 0 || body[3] != 0 {
		return 0, Route{}
	}
	attrs := attributes(body[12..])!
	// Input-interface selectors, multipath, cross-family next hops,
	// encapsulation and next-hop objects need their own route semantics.
	for attribute, _ in attrs {
		kind := attribute & nla_type_mask
		if kind in [rta_src, rta_iif, rta_multipath, rta_via, rta_newdst, rta_encap_type, rta_encap,
			rta_nh_id]! || (kind != attribute
			&& kind in [rta_dst, rta_oif, rta_gateway, rta_priority, rta_prefsrc, rta_table]!) {
			return 0, Route{}
		}
	}
	if rta_oif !in attrs { return 0, Route{} }
	index := route_number(attrs, rta_oif, 0)!
	if index == 0 { return error('invalid route interface index') }
	ipv4 := body[0] == 2
	prefix := body[1]
	if prefix > if ipv4 { u8(32) } else { u8(128) } {
		return error('invalid route prefix length')
	}
	mut destination := route_address(attrs, rta_dst, ipv4)!
	if destination == '' {
		if prefix != 0 { return error('route destination is missing') }
		destination = if ipv4 { '0.0.0.0' } else { '::' }
	}
	return index, Route{
		family:           if ipv4 { 'ipv4' } else { 'ipv6' }
		destination:      destination
		prefix:           prefix
		gateway:          route_address(attrs, rta_gateway, ipv4)!
		preferred_source: route_address(attrs, rta_prefsrc, ipv4)!
		table:            route_number(attrs, rta_table, u32(body[4]))!
		protocol:         body[5]
		scope:            body[6]
		metric:           route_number(attrs, rta_priority, 0)!
	}
}

fn decode_routes(before [][]u8, messages [][]u8, after [][]u8) !RouteInventory {
	first := decode_inventory(before, [])!.interfaces
	last := decode_inventory(after, [])!.interfaces
	changed := 'network interface identities changed during the route dump. Run the command again.'
	if first.len != last.len { return error(changed) }
	mut interfaces := []RouteInterface{cap: last.len}
	mut indices := map[u32]int{}
	for i, link in last {
		prior := first[i]
		if prior.index != link.index || prior.name != link.name || prior.link_type != link.link_type
			|| prior.hardware_address != link.hardware_address {
			return error(changed)
		}
		indices[link.index] = i
		interfaces << RouteInterface{ index: link.index, name: link.name }
	}
	for message in messages {
		index, route := decode_route(message)!
		if index == 0 { continue }
		slot := indices[index] or { return error(changed) }
		interfaces[slot].routes << route
	}
	return RouteInventory{ interfaces: interfaces }
}
