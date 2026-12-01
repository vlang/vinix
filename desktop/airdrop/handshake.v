// SPDX-License-Identifier: GPL-2.0-or-later
module airdrop

import crypto.hkdf
import crypto.rand
import crypto.sha256
import crypto.subtle
import encoding.binary
import x.crypto.curve25519

const protocol = 'VINIX-AIRDROP/1'
const public_key_size = 32
const commitment_size = 32
const reveal_size = 64

struct SessionKeys {
	sender   []u8
	receiver []u8
	code     string
}

fn commitment(reveal []u8, role u8) []u8 {
	mut digest := sha256.new()
	digest.write(protocol.bytes()) or { panic(err) }
	digest.write([role]) or { panic(err) }
	digest.write(reveal) or { panic(err) }
	return digest.sum([]u8{})
}

// Each side commits to its ephemeral public key and random nonce before
// seeing its peer's reveal. This prevents adapting either value to grind
// for a matching comparison code during a single handshake.
fn handshake(w Wire, sender bool) !SessionKeys {
	mut private := rand.bytes(32)!
	defer { unsafe { private.free() } }
	mut base := [32]u8{}
	base[0] = 9
	public := curve25519.x25519(mut private, unsafe { (&base[0]).vbytes(32) })!
	defer { unsafe { public.free() } }
	mut local := rand.bytes(reveal_size)!
	defer { unsafe { local.free() } }
	copy(mut local, public)
	role := if sender { u8(1) } else { u8(2) }
	remote_role := if sender { u8(2) } else { u8(1) }
	local_commit := commitment(local, role)
	defer { unsafe { local_commit.free() } }
	mut remote_commit := []u8{len: commitment_size}
	defer { unsafe { remote_commit.free() } }
	mut remote := []u8{len: reveal_size}
	defer { unsafe { remote.free() } }
	if sender {
		w.write(protocol.bytes())!
		w.write(local_commit)!
		w.read(mut remote_commit)!
		w.write(local)!
		w.read(mut remote)!
	} else {
		mut magic := []u8{len: protocol.len}
		defer { unsafe { magic.free() } }
		w.read(mut magic)!
		if magic.bytestr() != protocol {
			return error('The other device uses an incompatible transfer protocol.')
		}
		w.read(mut remote_commit)!
		w.write(local_commit)!
		w.read(mut remote)!
	}
	expected := commitment(remote, remote_role)
	defer { unsafe { expected.free() } }
	if subtle.constant_time_compare(remote_commit, expected) != 1 {
		return error('The other device failed verification.')
	}
	if !sender {
		w.write(local)!
	}
	secret := curve25519.x25519(mut private, unsafe { remote[..public_key_size] })!
	defer { unsafe { secret.free() } }
	mut transcript := sha256.new()
	transcript.write(if sender { local } else { remote })!
	transcript.write(if sender { remote } else { local })!
	salt := transcript.sum([]u8{})
	defer { unsafe { salt.free() } }
	material := hkdf.key[&sha256.Digest](sha256.new, secret, salt, protocol, 72)!
	defer { unsafe { material.free() } }
	number := binary.big_endian_u64(unsafe { material[64..] }) % 100000000
	return SessionKeys{
		sender:   material[..32].clone()
		receiver: material[32..64].clone()
		code:     '${number / 10000:04}-${number % 10000:04}'
	}
}

fn (keys &SessionKeys) free() {
	unsafe {
		keys.sender.free()
		keys.receiver.free()
		keys.code.free()
	}
}
