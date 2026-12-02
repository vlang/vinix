// SPDX-License-Identifier: ISC
// Copyright (c) 2026 Alexander Medvednikov
//
// Fixed-storage SHA-1, HMAC-SHA-1 and the pairwise master key of a WPA2-Personal
// network. No allocator, strings or floating point operations, and the passphrase and
// what is made of it are erased from the stack.
//
// Two drivers need it and neither needs the other: ath10k runs the whole WPA2
// handshake itself, the firmware of Apple's N1 runs it from the key this makes.
module wpapsk

fn C.__builtin_alloca(uint) voidptr

pub struct Sha1 {
mut:
	state  [5]u32
	block  [64]u8
	used   u32
	length u64
}

struct SecretByte {
mut:
	volatile value u8
}

// Volatile stores, which the compiler may not leave out for being the last.
pub fn erase(data voidptr, size u64) {
	for i in u64(0) .. size {
		unsafe {
			(&SecretByte(u64(data) + i)).value = 0
		}
	}
}

pub fn sha1_new() Sha1 {
	return Sha1{ state: [u32(0x67452301), 0xefcdab89, 0x98badcfe, 0x10325476, 0xc3d2e1f0]! }
}

fn rotate(n u32, bits int) u32 { return (n << bits) | (n >> (32 - bits)) }

// All indices in these routines are bounded by the fixed work buffers and
// the validated credential sizes. The code also runs without V's runtime.
@[direct_array_access]
fn (mut s Sha1) compress() {
	mut w := [80]u32{}
	for i in 0 .. 16 {
		j := i * 4
		w[i] = u32(s.block[j]) << 24 | u32(s.block[j + 1]) << 16 | u32(s.block[j + 2]) << 8 | u32(s.block[j + 3])
	}
	for i in 16 .. 80 { w[i] = rotate(w[i - 3] ^ w[i - 8] ^ w[i - 14] ^ w[i - 16], 1) }
	mut a := s.state[0]
	mut b := s.state[1]
	mut c := s.state[2]
	mut d := s.state[3]
	mut e := s.state[4]
	for i in 0 .. 80 {
		f := if i < 20 {
			(b & c) | (~b & d)
		} else if i < 40 || i >= 60 {
			b ^ c ^ d
		} else {
			(b & c) | (b & d) | (c & d)
		}
		k := if i < 20 {
			u32(0x5a827999)
		} else if i < 40 {
			u32(0x6ed9eba1)
		} else if i < 60 {
			u32(0x8f1bbcdc)
		} else {
			u32(0xca62c1d6)
		}
		temporary := rotate(a, 5) + f + e + k + w[i]
		e = d
		d = c
		c = rotate(b, 30)
		b = a
		a = temporary
	}
	s.state[0] += a
	s.state[1] += b
	s.state[2] += c
	s.state[3] += d
	s.state[4] += e
}

@[direct_array_access]
pub fn (mut s Sha1) byte(value u8) {
	s.block[s.used] = value
	s.used++
	s.length++
	if s.used == 64 {
		s.compress()
		s.used = 0
	}
}

pub fn (mut s Sha1) update(data &u8, size u32) {
	for i in u32(0) .. size { s.byte(unsafe { data[i] }) }
}

@[direct_array_access]
pub fn (mut s Sha1) finish() [20]u8 {
	bits := s.length * 8
	s.byte(0x80)
	for s.used != 56 { s.byte(0) }
	for shift := 56; shift >= 0; shift -= 8 { s.byte(u8(bits >> shift)) }
	mut result := [20]u8{}
	for i in 0 .. 20 { result[i] = u8(s.state[i / 4] >> ((3 - i % 4) * 8)) }
	return result
}

@[direct_array_access]
pub fn hmac_sha1(key &u8, key_size u32, data &u8, size u32) [20]u8 {
	mut k := [64]u8{}
	if key_size > 64 {
		mut digest := sha1_new()
		digest.update(key, key_size)
		hash := digest.finish()
		for i in 0 .. 20 { k[i] = hash[i] }
	} else {
		for i in u32(0) .. key_size { k[i] = unsafe { key[i] } }
	}
	// Taken from the stack by hand: V would move them to the heap for erase().
	mut inner := unsafe { &Sha1(C.__builtin_alloca(sizeof(Sha1))) }
	unsafe { *inner = sha1_new() }
	for i in 0 .. 64 { inner.byte(k[i] ^ 0x36) }
	inner.update(data, size)
	inner_hash := inner.finish()
	mut outer := unsafe { &Sha1(C.__builtin_alloca(sizeof(Sha1))) }
	unsafe { *outer = sha1_new() }
	for i in 0 .. 64 { outer.byte(k[i] ^ 0x5c) }
	outer.update(unsafe { &inner_hash[0] }, 20)
	result := outer.finish()
	erase(unsafe { &k[0] }, 64)
	erase(inner, sizeof(Sha1))
	erase(outer, sizeof(Sha1))
	return result
}

struct Derivation {
mut:
	salt     [36]u8
	value    [20]u8
	combined [20]u8
}

// PBKDF2-HMAC-SHA1 of 4096 rounds, as 802.11 makes the key of a network of its
// passphrase and name. False, and nothing in `pmk` (32 bytes), if they cannot be one.
@[direct_array_access]
pub fn derive_pmk(passphrase &u8, passphrase_size u32, ssid &u8, ssid_size u32, pmk &u8) bool {
	if passphrase_size < 8 || passphrase_size > 63 || ssid_size == 0 || ssid_size > 32 {
		return false
	}
	// As in hmac_sha1().
	mut d := unsafe { &Derivation(C.__builtin_alloca(sizeof(Derivation))) }
	erase(d, sizeof(Derivation))
	for i in u32(0) .. ssid_size { d.salt[i] = unsafe { ssid[i] } }
	for block in 1 .. 3 {
		d.salt[ssid_size + 3] = u8(block)
		d.value = hmac_sha1(passphrase, passphrase_size, unsafe { &d.salt[0] }, ssid_size + 4)
		d.combined = d.value
		for _ in 1 .. 4096 {
			d.value = hmac_sha1(passphrase, passphrase_size, unsafe { &d.value[0] }, 20)
			for i in 0 .. 20 { d.combined[i] ^= d.value[i] }
		}
		for i in 0 .. 20 {
			position := (block - 1) * 20 + i
			if position < 32 { unsafe { pmk[position] = d.combined[i] } }
		}
	}
	erase(d, sizeof(Derivation))
	return true
}
