// SPDX-License-Identifier: GPL-2.0-only
module networkheadercore

fn test_linux_crc_seed_final_xor_and_incremental_updates() {
	bytes := [u8(0x31), 0x32, 0x33, 0x34, 0x35, 0x36, 0x37, 0x38, 0x39]!
	unsafe {
		assert network_crc32(0x12345678, nil, 0) == 0x12345678
		// CRC-32/ISO-HDLC check value cbf43926, before the final XOR.
		assert network_crc32(0xffffffff, &bytes[0], 9) == 0x340bc6d9
		assert network_crc32(0, &bytes[0], 9) == 0x2dfd2d88
		first := network_crc32(0xffffffff, &bytes[0], 4)
		assert network_crc32(first, &bytes[4], 5) == 0x340bc6d9
	}
}

fn test_ipv6_pseudoheader_native_order_seed_carries_and_unaligned_input() {
	source := [u8(0x20), 0x01, 0x0d, 0xb8, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 1]!
	destination := [u8(0x20), 0x01, 0x0d, 0xb8, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 2]!
	unsafe {
		// Wire-order checksums a470, 9fa7 and 3bd8 for these headers.
		assert network_ipv6_checksum(&source[0], &destination[0], 20, 6, 0) == 0x70a4
		assert network_ipv6_checksum(&source[0], &destination[0], 1234, 17, 0) == 0xa79f
		assert network_ipv6_checksum(&source[0], &destination[0], 0x12345678, 6, 0) == 0xd83b
		assert network_ipv6_checksum(&source[0], &destination[0], 20, 6, 0xffffffff) == 0x70a4
		assert network_ipv6_checksum(&source[0], &destination[0], 20, 6, 0x12345678) == 0x07f8
		mut shifted_source := [18]u8{}
		mut shifted_destination := [18]u8{}
		for index in 0 .. 16 {
			shifted_source[index + 1] = source[index]
			shifted_destination[index + 1] = destination[index]
		}
		assert network_ipv6_checksum(&shifted_source[1], &shifted_destination[1], 20, 6, 0) == 0x70a4
		zero := [16]u8{}
		assert network_ipv6_checksum(&zero[0], &zero[0], 0, 0, 0) == 0xffff
		assert network_ipv6_checksum(&zero[0], &zero[0], 0, 0, 0xffffffff) == 0
	}
}

fn test_wide_multiply_divide_exact_quotients_and_return_overflow() {
	maximum := u64(0xffffffffffffffff)
	assert network_mul_div(0, maximum, 1) == 0
	assert network_mul_div(123456789, 1000, 100) == 1234567890
	assert network_mul_div(maximum, maximum, maximum) == maximum
	assert network_mul_div(maximum, maximum, maximum - 1) == 0
	assert network_mul_div(maximum, 2, 3) == 0xaaaaaaaaaaaaaaaa
	assert network_mul_div(0x8000000000000000, 0x8000000000000000, 0x8000000000000001) == 0x7fffffffffffffff
	assert network_mul_div(0xffffffff00000000, 0x100000001, 0x100000000) == maximum
	assert network_mul_div(0x100000001, 0x100000001, 0xffffffff) == 0x100000003
	values := [u64(0), 1, 2, 0xffffffff, 0x100000000, 0x8000000000000000, maximum]!
	for value in values {
		assert network_mul_div(value, maximum, maximum) == value
		assert network_mul_div(value, 17, 17) == value
		assert network_mul_div(maximum, value, maximum) == value
	}
}
