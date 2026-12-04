// SPDX-License-Identifier: GPL-2.0-only
// Match the original Linux scalar and const-pointer declarations exactly.
@[translated]
module networkheadercore
#include "linuxkpi_network_math_v_contract.h"

@[typedef]
struct C.vne_const_u8 {}
@[typedef]
struct C.vne_const_in6 {}

fn C.BUG()

fn arithmetic_linux_u64(value u64) C.vnd_u64 {
	mut result := C.vnd_u64{}
	unsafe { C.memcpy(&result, &value, 8) }
	return result
}

@[export: 'crc32_le']
pub fn ethernet_crc32(seed u32, bytes &C.vne_const_u8, length uint) u32 {
	return network_crc32(seed, unsafe { &u8(bytes) }, length)
}

@[export: 'csum_ipv6_magic']
pub fn ethernet_ipv6_checksum(source &C.vne_const_in6, destination &C.vne_const_in6,
	length u32, protocol u8, initial u32) u16 {
	return network_ipv6_checksum(unsafe { &u8(source) }, unsafe { &u8(destination) },
		length, protocol, initial)
}

@[export: 'mul_u64_u64_div_u64']
pub fn ethernet_mul_div(left C.vnd_u64, right C.vnd_u64, divisor C.vnd_u64) C.vnd_u64 {
	denominator := dma_mask_bits(divisor)
	if denominator == 0 { C.BUG(); return arithmetic_linux_u64(0) }
	return arithmetic_linux_u64(network_mul_div(dma_mask_bits(left), dma_mask_bits(right), denominator))
}
