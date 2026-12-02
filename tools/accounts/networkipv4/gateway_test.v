// SPDX-License-Identifier: GPL-2.0-or-later
module networkipv4

fn test_canonical_ipv4_gateway_addresses() ! {
	assert parse_address('10.0.2.3')! == 0x0302000a
	assert dotted(parse_address('10.0.2.3')!) == '10.0.2.3'
	for value in ['10.0.02.3', '10.0.2.256', '10.0.2.+3', '10.0.2.03', '10.0.2.3\n', '10.0.2', '10..2.3'] {
		if _ := parse_address(value) { assert false, value }
	}
}

fn test_gateway_review_binds_request_to_snapshot() ! {
	state := GatewayState{boot: [u8(1), 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15, 16]!,
		link: 4, revision: 3, index: 2, address: 0x0602000a, mask: 0xf0ffffff, gateway: 0x0302000a,
		mac: [u8(0x52), 0x54, 0, 1, 2, 3, 0, 0]!}
	candidate := parse_address('10.0.2.13')!
	state.check(candidate)!
	assert sizeof(GatewayState) == 56 && sizeof(GatewayChange) == 64
	assert state.status_text().contains('address\t10.0.2.6/28\ngateway\t10.0.2.3\n')
	expected := state.fingerprint(candidate)
	assert expected.len == 64 && state.fingerprint(parse_address('10.0.2.12')!) != expected
	assert GatewayState{...state, link: 5}.fingerprint(candidate) != expected
	assert GatewayState{...state, revision: 4}.fingerprint(candidate) != expected
	assert GatewayState{...state, gateway: 0x0402000a}.fingerprint(candidate) != expected
	for value in ['10.0.2.0', '10.0.2.3', '10.0.2.6', '10.0.2.15', '10.0.2.18'] {
		bad := parse_address(value)!
		state.check(bad) or { continue }
		assert false, value
	}
}

fn test_static_profile_parses_the_same_narrow_ipv4_shape() ! {
	profile := parse_profile('10.0.2.22/29,10.0.2.18')!
	assert profile == Profile{0x1602000a, 29, 0x1202000a}
	assert profile.mask() == 0xf8ffffff
	assert sizeof(ProfileChange) == 72
	for malformed in ['dhcp', '10.0.2.22/29', '10.0.2.22/029,10.0.2.18', '10.0.2.22/31,10.0.2.18',
		'10.0.2.22/29,10.0.2.3', '10.0.2.23/29,10.0.2.18', '10.0.2.22/29,10.0.2.16',
		'10.0.2.22/29,10.0.2.22', '10.0.2.022/29,10.0.2.18', '10.0.2.22/29,10.0.2.18\n',
		'126.0.2.1/7,126.0.2.2', '169.254.0.2/24,169.254.0.1', '224.2.3.2/24,224.2.3.3'] {
		if _ := parse_profile(malformed) { assert false, malformed }
	}
}

fn test_profile_review_binds_all_changes_and_revisions() ! {
	state := GatewayState{
		link: 3
		revision: 11
		index: 2
		address: 0x0602000a
		mask: 0xf0ffffff
		gateway: 0x0302000a
	}
	profile := parse_profile('10.0.2.22/29,10.0.2.18')!
	current := parse_profile('10.0.2.6/28,10.0.2.3')!
	state.check_profile(profile)!
	if _ := state.check_profile(current) { assert false }
	fingerprint := state.profile_fingerprint(profile)
	assert fingerprint.len == 64
	assert state.fingerprint(profile.gateway) != fingerprint
	assert state.profile_fingerprint(Profile{...profile, prefix: 28}) != fingerprint
	assert state.profile_fingerprint(Profile{...profile, address: 0x1502000a}) != fingerprint
	assert state.profile_fingerprint(Profile{...profile, gateway: 0x1102000a}) != fingerprint
	assert GatewayState{...state, revision: 12}.profile_fingerprint(profile) != fingerprint
	assert GatewayState{...state, link: 4}.profile_fingerprint(profile) != fingerprint
}
