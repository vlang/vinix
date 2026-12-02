// SPDX-License-Identifier: GPL-2.0-or-later
module networkinterfaces

import encoding.binary

fn link_message(index u32, name string) []u8 {
	mut body := []u8{len: 16}
	binary.little_endian_put_u32_at(mut body, index, 4)
	put_attribute(mut body, 3, (name + '\x00').bytes())
	return body
}

fn test_route_decodes_connected_ipv4_and_ipv6_default() ! {
	mut connected := [u8(2), 28, 0, 0, 254, 2, 253, 1, 0, 0, 0, 0]
	put_attribute(mut connected, rta_oif, [u8(2), 0, 0, 0])
	put_attribute(mut connected, rta_dst, [u8(192), 0, 2, 16])
	put_attribute(mut connected, rta_prefsrc, [u8(192), 0, 2, 17])
	index, route := decode_route(connected)!
	assert index == 2
	assert route == Route{'ipv4', '192.0.2.16', 28, '', '192.0.2.17', 254, 2, 253, 0}

	mut default := [u8(10), 0, 0, 0, 0, 4, 0, 1, 0, 0, 0, 0]
	put_attribute(mut default, rta_oif, [u8(2), 0, 0, 0])
	put_attribute(mut default, rta_gateway, [u8(0xfe), 0x80, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
		0, 1])
	put_attribute(mut default, rta_table, [u8(44), 1, 0, 0])
	put_attribute(mut default, rta_priority, [u8(100), 0, 0, 0])
	id, ipv6 := decode_route(default)!
	assert id == 2
	assert ipv6 == Route{'ipv6', '::', 0, 'fe80::1', '', 300, 4, 0, 100}
}

fn test_route_decoder_skips_multipath_and_refuses_malformed_route_data() ! {
	mut default := [u8(2), 0, 0, 0, 254, 4, 0, 1, 0, 0, 0, 0]
	put_attribute(mut default, rta_oif, [u8(2), 0, 0, 0])
	mut multipath := default.clone()
	put_attribute(mut multipath, rta_multipath, [u8(8), 0, 0, 0, 3, 0, 0, 0])
	skipped, _ := decode_route(multipath)!
	assert skipped == 0
	mut encapsulated := default.clone()
	put_attribute(mut encapsulated, rta_encap | u16(0x8000), [u8(4), 0, 1, 0])
	excluded, _ := decode_route(encapsulated)!
	assert excluded == 0
	mut flagged_gateway := default.clone()
	put_attribute(mut flagged_gateway, rta_gateway | u16(0x4000), [u8(192), 0, 2, 1])
	unrecognized, _ := decode_route(flagged_gateway)!
	assert unrecognized == 0
	mut broken := default.clone()
	put_attribute(mut broken, rta_gateway, [u8(192), 0, 2])
	if _, _ := decode_route(broken) {
		assert false, 'accepted a truncated gateway'
	}
	default[1] = 24
	if _, _ := decode_route(default) {
		assert false, 'accepted a missing nondefault destination'
	}
}

fn test_routes_require_matching_link_snapshots_and_keep_route_less_interfaces() ! {
	lo := link_message(1, 'lo')
	eth := link_message(2, 'eth0')
	mut default := [u8(2), 0, 0, 0, 254, 4, 0, 1, 0, 0, 0, 0]
	put_attribute(mut default, rta_oif, [u8(2), 0, 0, 0])
	put_attribute(mut default, rta_gateway, [u8(192), 0, 2, 1])
	snapshot := decode_routes([lo, eth], [default], [eth, lo])!
	assert snapshot.version == 1
	assert snapshot.interfaces[0].name == 'lo'
	assert snapshot.interfaces[0].routes.len == 0
	assert snapshot.interfaces[1].name == 'eth0'
	assert snapshot.interfaces[1].routes == [Route{'ipv4', '0.0.0.0', 0, '192.0.2.1', '', 254, 4, 0, 0}]
	if _ := decode_routes([lo, eth], [default], [lo, link_message(2, 'eth-new')]) {
		assert false, 'accepted a different interface identity'
	}
	if _ := decode_routes([lo], [default], [lo]) {
		assert false, 'accepted a route for an absent interface'
	}
}
