// SPDX-License-Identifier: GPL-2.0-or-later
module trialboot

import crypto.sha256
import json2
import os
import tools.packages.pkgcore

pub const release_path = '/etc/vinix-release'
pub const image_id_path = '/.vinix-image-id'
pub const init_path = '/sbin/init'
const source_image_id_path = '/.vinix-source-image-id'

pub struct Receipt {
pub:
	format          int    @[required]
	challenge       string @[required]
	architecture    string @[required]
	release         string @[required]
	root            string @[required]
	release_sha256  string @[required]
	image_id_sha256 string @[required]
	init_sha256     string @[required]
}

fn read_small(path string, limit int) !string {
	mut file := os.open(path)!
	defer { file.close() }
	mut data := []u8{len: limit + 1}
	mut length := 0
	for length < data.len {
		mut remaining := unsafe { data[length..] }
		count := file.read(mut remaining) or {
			if err is os.Eof { break }
			return err
		}
		if count == 0 { break }
		length += count
	}
	if length > limit { return error('${path} exceeds the trial receipt read limit') }
	return data[..length].bytestr()
}

fn root_filesystem(mounts string) !string {
	mut root := ''
	for line in mounts.split_into_lines() {
		fields := line.fields()
		if fields.len < 3 || fields[1] != '/' { continue }
		if root != '' { return error('the guest has more than one root mount') }
		root = fields[2]
	}
	return root
}

// The workstation checks these guest observations against the selected signed
// trial image. The caller supplies a fresh challenge for this observation.
pub fn collect(challenge string) !Receipt {
	return measure(challenge, 'tmpfs', image_id_path)
}

fn measure(challenge string, expected_root string, source_marker string) !Receipt {
	if !pkgcore.digest_valid(challenge) {
		return error('expected a 64-digit lowercase hexadecimal trial challenge')
	}
	platform := os.uname()
	if platform.sysname != 'Vinix' || platform.machine !in ['x86_64', 'aarch64']! {
		return error('capture the boot receipt inside a supported Vinix guest')
	}
	root := root_filesystem(read_small('/proc/mounts', 64 * 1024)!)!
	if root != expected_root { return error('the boot receipt requires a ${expected_root} root') }
	release_bytes := read_small(release_path, 256)!
	return Receipt{
		format:          1
		challenge:       challenge
		architecture:    platform.machine
		release:         release_bytes.trim_space()
		root:            root
		release_sha256:  sha256.hexhash(release_bytes)
		image_id_sha256: pkgcore.hash_file(source_marker)!
		init_sha256:     pkgcore.hash_file(init_path)!
	}
}

pub fn (receipt Receipt) encode() string {
	return json2.encode(receipt)
}
