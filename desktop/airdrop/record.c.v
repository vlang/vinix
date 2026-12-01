// SPDX-License-Identifier: GPL-2.0-or-later
module airdrop

import encoding.binary

#flag -I @VEXEROOT/thirdparty/mbedtls/include
#include <mbedtls/chachapoly.h>

@[typedef]
struct C.mbedtls_chachapoly_context {}

fn C.mbedtls_chachapoly_init(&C.mbedtls_chachapoly_context)
fn C.mbedtls_chachapoly_free(&C.mbedtls_chachapoly_context)
fn C.mbedtls_chachapoly_setkey(&C.mbedtls_chachapoly_context, &u8) int
fn C.mbedtls_chachapoly_encrypt_and_tag(&C.mbedtls_chachapoly_context, uint, &u8, &u8, uint, &u8, &u8, &u8) int
fn C.mbedtls_chachapoly_auth_decrypt(&C.mbedtls_chachapoly_context, uint, &u8, &u8, uint, &u8, &u8, &u8) int

const chunk_size = 64 * 1024
const tag_size = 16

// Each direction has its own derived key and counts records from zero.
// Callers agree on the record length and bind the message type as AEAD data.
struct Record {
mut:
	cipher C.mbedtls_chachapoly_context
	seq    u64
	buf    []u8
}

fn (mut r Record) init(key []u8) ! {
	C.mbedtls_chachapoly_init(unsafe { &r.cipher })
	if C.mbedtls_chachapoly_setkey(unsafe { &r.cipher }, key.data) != 0 {
		return error('Could not initialize transfer encryption.')
	}
	r.buf = []u8{len: chunk_size + tag_size}
}

fn (mut r Record) free() {
	C.mbedtls_chachapoly_free(unsafe { &r.cipher })
	unsafe { r.buf.free() }
}

fn (mut r Record) write(wire Wire, kind u8, plain []u8) ! {
	mut nonce := [12]u8{}
	mut counter := unsafe { (&nonce[4]).vbytes(8) }
	binary.big_endian_put_u64(mut counter, r.seq)
	if unsafe {
		C.mbedtls_chachapoly_encrypt_and_tag(&r.cipher, uint(plain.len), &nonce[0], &kind, 1,
			plain.data, r.buf.data, &u8(r.buf.data) + plain.len)
	} != 0 {
		return error('Could not encrypt the transfer.')
	}
	wire.write(unsafe { r.buf[..plain.len + tag_size] })!
	r.seq++
}

fn (mut r Record) read(wire Wire, kind u8, mut plain []u8) ! {
	mut framed := unsafe { r.buf[..plain.len + tag_size] }
	wire.read(mut framed)!
	mut nonce := [12]u8{}
	mut counter := unsafe { (&nonce[4]).vbytes(8) }
	binary.big_endian_put_u64(mut counter, r.seq)
	if unsafe {
		C.mbedtls_chachapoly_auth_decrypt(&r.cipher, uint(plain.len), &nonce[0], &kind, 1,
			&u8(r.buf.data) + plain.len, r.buf.data, plain.data)
	} != 0 {
		return error('Transfer verification failed.')
	}
	r.seq++
}
