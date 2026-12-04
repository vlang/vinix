// SPDX-License-Identifier: GPL-2.0-only
// Allocation-free arithmetic used by the original Linux Ethernet interfaces.
// CRC convention follows Linux lib/crc32.c: supplied seed, no final XOR.
module networkheadercore

fn network_crc32(seed u32, bytes &u8, length uint) u32 {
	mut result := seed
	unsafe {
		for index := uint(0); index < length; index++ {
			result ^= u32(bytes[index])
			for _ in 0 .. 8 {
				result = (result >> 1) ^ if result & 1 != 0 { u32(0xedb88320) } else { u32(0) }
			}
		}
	}
	return result
}

// Linux __wsum is an unfolded native-order sum. x86-64 returns __sum16
// in native order, ready to store directly in a network header. Byte loads
// also support unaligned addresses without violating strict aliasing.
fn network_ipv6_checksum(source &u8, destination &u8, length u32, protocol u8, initial u32) u16 {
	mut total := u64(initial)
	unsafe {
		for offset := 0; offset < 16; offset += 2 {
			total += u64(source[offset]) | (u64(source[offset + 1]) << 8)
			total += u64(destination[offset]) | (u64(destination[offset + 1]) << 8)
		}
	}
	total += u64((length >> 24) | ((length >> 8) & 0x0000ff00)
		| ((length << 8) & 0x00ff0000) | (length << 24))
	total += u64(protocol) << 24
	for total >> 16 != 0 { total = (total & 0xffff) + (total >> 16) }
	return u16(0xffff) ^ u16(total)
}

// Exact 128-bit product divided by a nonzero 64-bit divisor. Return the low
// 64 quotient bits if the mathematical result is wider, as unsigned return
// conversion does. The ABI caller rejects a zero divisor before entry.
fn network_mul_div(left u64, right u64, divisor u64) u64 {
	left_low := u64(u32(left))
	left_high := left >> 32
	right_low := u64(u32(right))
	right_high := right >> 32
	word0 := left_low * right_low
	intermediate := left_high * right_low + (word0 >> 32)
	word2 := intermediate >> 32
	word1 := u64(u32(intermediate)) + left_low * right_high
	high := left_high * right_high + word2 + (word1 >> 32)
	low := (word1 << 32) | u64(u32(word0))
	if high == 0 { return low / divisor }

	// Discarding whole multiples of divisor from the upper word changes
	// only quotient bits above the 64-bit result.
	mut remainder := high % divisor
	mut quotient := u64(0)
	for bit := 63; bit >= 0; bit-- {
		carry := remainder >> 63 != 0
		remainder = (remainder << 1) | ((low >> u32(bit)) & 1)
		if carry || remainder >= divisor {
			remainder -= divisor
			quotient |= u64(1) << u32(bit)
		}
	}
	return quotient
}
