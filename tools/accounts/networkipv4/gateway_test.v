// SPDX-License-Identifier: GPL-2.0-or-later
module networkipv4

fn test_canonical_ipv4_gateway_addresses() ! {
	assert parse_gateway('10.0.2.3')! == 0x0302000a
	assert dotted(parse_gateway('10.0.2.3')!) == '10.0.2.3'
	for value in ['10.0.02.3', '10.0.2.256', '10.0.2.+3', '10.0.2.03', '10.0.2.3\n', '10.0.2', '10..2.3'] {
		if _ := parse_gateway(value) { assert false, value }
	}
}

fn test_gateway_review_binds_request_to_snapshot() ! {
	state := GatewayState{boot: [u8(1), 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15, 16]!,
		link: 4, revision: 3, index: 2, address: 0x0602000a, mask: 0xf0ffffff, gateway: 0x0302000a,
		mac: [u8(0x52), 0x54, 0, 1, 2, 3, 0, 0]!}
	candidate := parse_gateway('10.0.2.13')!
	state.check(candidate)!
	assert sizeof(GatewayState) == 56 && sizeof(GatewayChange) == 64
	assert state.status_text().contains('address\t10.0.2.6/28\ngateway\t10.0.2.3\n')
	expected := state.fingerprint(candidate)
	assert expected.len == 64 && state.fingerprint(parse_gateway('10.0.2.12')!) != expected
	assert GatewayState{...state, link: 5}.fingerprint(candidate) != expected
	assert GatewayState{...state, revision: 4}.fingerprint(candidate) != expected
	assert GatewayState{...state, gateway: 0x0402000a}.fingerprint(candidate) != expected
	for value in ['10.0.2.0', '10.0.2.3', '10.0.2.6', '10.0.2.15', '10.0.2.18'] {
		bad := parse_gateway(value)!
		state.check(bad) or { continue }
		assert false, value
	}
}
