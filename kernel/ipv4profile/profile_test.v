// SPDX-License-Identifier: GPL-2.0-only
module ipv4profile

fn test_complete_static_profile() {
	profile := parse('10.0.2.6/28,10.0.2.3') or { panic('profile rejected') }
	assert profile.mode == .static_address
	assert profile.address == 0x0a000206
	assert profile.mask() == 0xfffffff0
	assert profile.gateway == 0x0a000203
	smallest := parse('192.0.2.1/30,192.0.2.2') or { panic('smallest subnet rejected') }
	assert smallest.address & smallest.mask() == 0xc0000200
	assert (parse('192.0.2.1/7,193.0.2.1') or { panic('non-overlapping subnet rejected') }).prefix == 7
}

fn test_unsafe_or_partial_profiles_are_rejected() {
	for value in ['', 'static', '192.0.2.1', '192.0.2.1/24', '192.0.2.1/24,', '192.0.2.1/24,192.0.3.1',
		'192.0.2.1/24,192.0.2.1', '192.0.2.0/24,192.0.2.1', '192.0.2.255/24,192.0.2.1',
		'192.0.2.1/24,192.0.2.0', '192.0.2.1/24,192.0.2.255', '192.0.2.1/024,192.0.2.2',
		'192.0.02.1/24,192.0.2.2', '192.0.2.1/24,192.0.2.256', '192.0.2.1/0,192.0.2.2',
		'192.0.2.1/31,192.0.2.2', '192.0.2.1/32,192.0.2.2', '192.0.2.1/24,192.0.2.2,',
		'192.0.2.1/24,192.0.2.2\n', '192.0.2.1/24,192.0.2.2\x00', '0.0.2.1/24,0.0.2.2',
		'127.0.2.1/24,127.0.2.2', '169.254.2.1/24,169.254.2.2', '224.0.2.1/24,224.0.2.2',
		'240.0.2.1/24,240.0.2.2', '10.0.0.2/1,10.0.0.1', '126.0.2.1/7,126.0.2.2'] {
		if profile := parse(value) {
			assert false, 'accepted ${value}: ${profile}'
		}
	}
}

fn test_boot_option_requires_one_exact_token() {
	assert boot_profile('').mode == .dhcp
	assert boot_profile('other=vinix.ipv4=off vinix.ipv4.other=bad').mode == .dhcp
	assert boot_profile('other=1\tvinix.ipv4=dhcp  vinix.test=1').mode == .dhcp
	assert boot_profile('vinix.ipv4=192.0.2.1/24,192.0.2.2').mode == .static_address
	for value in ['vinix.ipv4', 'vinix.ipv4=', 'vinix.ipv4=dhcp vinix.ipv4=dhcp',
		'vinix.ipv4=192.0.2.1/24,192.0.2.2\r\nvinix.ipv4=dhcp', 'vinix.ipv4=bad vinix.ipv4=dhcp'] {
		assert boot_profile(value).mode == .invalid, value
	}
}

fn test_live_netmask_requires_a_contiguous_static_prefix() {
	for prefix in 1 .. 31 {
		assert valid_static_mask(~u32(0) << (32 - prefix))
	}
	for malformed in [u32(0), 0xfffffffe, 0xffffffff, 0xff00ffff, 0x7fffffff, 0x00ffffff] {
		assert !valid_static_mask(malformed), malformed.hex()
	}
}
