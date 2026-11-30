// SPDX-License-Identifier: ISC
module ath10k

import wpapsk

// The driver has no use of its own for SHA-1 without HMAC; the test of the shared
// one's known answers goes through these.
struct Sha1 {
mut:
	hash wpapsk.Sha1
}

fn sha1_new() Sha1 { return Sha1{ hash: wpapsk.sha1_new() } }

fn (mut s Sha1) update(data Blob) { s.hash.update(data.data, data.len) }

fn (mut s Sha1) finish() [20]u8 { return s.hash.finish() }
