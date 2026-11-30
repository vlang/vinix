// SPDX-License-Identifier: ISC
// Copyright (c) 2026 Alexander Medvednikov
// Fixed-storage WPA2 key derivation and RFC 3394 AES key unwrapping.
// No allocator, strings, secret-bearing slices, or floating point operations.
module ath10k

import wpapsk

// SHA-1, HMAC and the key of a passphrase are shared with the driver of Apple's N1.
fn hmac_sha1(key Blob, data Blob) [20]u8 {
	return wpapsk.hmac_sha1(key.data, key.len, data.data, data.len)
}

pub fn derive_pmk(passphrase Blob, ssid Blob) ?[32]u8 {
	mut result := [32]u8{}
	if !wpapsk.derive_pmk(passphrase.data, passphrase.len, ssid.data, ssid.len, unsafe { &result[0] }) {
		return none
	}
	return result
}

fn blob_less(a Blob, b Blob) bool {
	for i in u32(0) .. a.len {
		x := unsafe { a.data[i] }
		y := unsafe { b.data[i] }
		if x != y { return x < y }
	}
	return false
}

pub fn derive_ptk(pmk &[32]u8, station &[6]u8, ap &[6]u8, snonce &[32]u8, anonce &[32]u8) [48]u8 {
	mut text := [100]u8{}
	label := 'Pairwise key expansion'
	for i in 0 .. label.len { text[i] = label[i] }
	sta := Blob{ data: unsafe { &station[0] }, len: 6 }
	bss := Blob{ data: unsafe { &ap[0] }, len: 6 }
	sta_first := blob_less(sta, bss)
	s := Blob{ data: unsafe { &snonce[0] }, len: 32 }
	a := Blob{ data: unsafe { &anonce[0] }, len: 32 }
	s_first := blob_less(s, a)
	for i in 0 .. 6 {
		text[23 + i] = unsafe { if sta_first { station[i] } else { ap[i] } }
		text[29 + i] = unsafe { if sta_first { ap[i] } else { station[i] } }
	}
	for i in 0 .. 32 {
		text[35 + i] = unsafe { if s_first { snonce[i] } else { anonce[i] } }
		text[67 + i] = unsafe { if s_first { anonce[i] } else { snonce[i] } }
	}
	mut ptk := [48]u8{}
	for block in 0 .. 3 {
		text[99] = u8(block)
		digest := hmac_sha1(Blob{ data: unsafe { &pmk[0] }, len: 32 }, Blob{ data: unsafe { &text[0] }, len: 100 })
		for i in 0 .. 20 { if block * 20 + i < 48 { ptk[block * 20 + i] = digest[i] } }
	}
	return ptk
}

fn gf_multiply(a u8, b u8) u8 {
	mut x := a
	mut y := b
	mut product := u8(0)
	for _ in 0 .. 8 {
		if y & 1 != 0 { product ^= x }
		high := x & 0x80
		x <<= 1
		if high != 0 { x ^= 0x1b }
		y >>= 1
	}
	return product
}

fn aes_substitute(value u8) u8 {
	mut inv := u8(0)
	if value != 0 {
		inv = 1
		mut base := value
		mut exponent := 254
		for exponent != 0 {
			if exponent & 1 != 0 { inv = gf_multiply(inv, base) }
			base = gf_multiply(base, base)
			exponent >>= 1
		}
	}
	mut result := inv ^ 0x63
	for shift in 1 .. 5 { result ^= (inv << shift) | (inv >> (8 - shift)) }
	return result
}

struct Aes128 {
mut:
	keys    [176]u8
	inverse [256]u8
}

fn aes128(key &[16]u8) Aes128 {
	mut aes := Aes128{}
	for i in 0 .. 16 { aes.keys[i] = unsafe { key[i] } }
	for i in 0 .. 256 { aes.inverse[aes_substitute(u8(i))] = u8(i) }
	mut rcon := u8(1)
	for position := 16; position < 176; position += 4 {
		mut temp := [aes.keys[position - 4], aes.keys[position - 3], aes.keys[position - 2],
			aes.keys[position - 1]]!
		if position % 16 == 0 {
			temp = [aes_substitute(temp[1]) ^ rcon, aes_substitute(temp[2]), aes_substitute(temp[3]),
				aes_substitute(temp[0])]!
			rcon = gf_multiply(rcon, 2)
		}
		for i in 0 .. 4 { aes.keys[position + i] = aes.keys[position + i - 16] ^ temp[i] }
	}
	return aes
}

fn (a &Aes128) decrypt(input &[16]u8) [16]u8 {
	mut state := [16]u8{}
	for i in 0 .. 16 { state[i] = unsafe { input[i] } ^ a.keys[160 + i] }
	for round := 9; round >= 0; round-- {
		previous := state
		for column in 0 .. 4 {
			for row in 0 .. 4 {
				state[column * 4 + row] = a.inverse[previous[((column - row + 4) % 4) * 4 + row]]
			}
		}
		for i in 0 .. 16 { state[i] ^= a.keys[round * 16 + i] }
		if round != 0 {
			for column in 0 .. 4 {
				i := column * 4
				x := [state[i], state[i + 1], state[i + 2], state[i + 3]]!
				state[i] = gf_multiply(x[0], 14) ^ gf_multiply(x[1], 11) ^ gf_multiply(x[2], 13) ^ gf_multiply(x[3], 9)
				state[i + 1] = gf_multiply(x[0], 9) ^ gf_multiply(x[1], 14) ^ gf_multiply(x[2], 11) ^ gf_multiply(x[3], 13)
				state[i + 2] = gf_multiply(x[0], 13) ^ gf_multiply(x[1], 9) ^ gf_multiply(x[2], 14) ^ gf_multiply(x[3], 11)
				state[i + 3] = gf_multiply(x[0], 11) ^ gf_multiply(x[1], 13) ^ gf_multiply(x[2], 9) ^ gf_multiply(x[3], 14)
			}
		}
	}
	return state
}

pub fn unwrap_key(kek &[16]u8, wrapped Blob, output &u8, capacity u32) ?u32 {
	if wrapped.len < 24 || wrapped.len % 8 != 0 || wrapped.len - 8 > capacity || wrapped.len > 512 {
		return none
	}
	n := (wrapped.len / 8) - 1
	mut a := [8]u8{}
	for i in 0 .. 8 { a[i] = unsafe { wrapped.data[i] } }
	for i in u32(0) .. wrapped.len - 8 {
		unsafe { output[i] = wrapped.data[8 + i] }
	}
	aes := aes128(kek)
	for round := 5; round >= 0; round-- {
		for i := n; i > 0; i-- {
			counter := u64(n) * u64(round) + i
			mut input := [16]u8{}
			for j in 0 .. 8 {
				input[j] = a[j] ^ u8(counter >> ((7 - j) * 8))
				input[8 + j] = unsafe { output[(i - 1) * 8 + u32(j)] }
			}
			value := aes.decrypt(unsafe { &input })
			for j in 0 .. 8 {
				a[j] = value[j]
				unsafe { output[(i - 1) * 8 + u32(j)] = value[8 + j] }
			}
		}
	}
	mut difference := u8(0)
	for byte in a { difference |= byte ^ 0xa6 }
	if difference != 0 {
		for i in u32(0) .. wrapped.len - 8 {
			unsafe { output[i] = 0 }
		}
		return none
	}
	return wrapped.len - 8
}
