// SPDX-License-Identifier: GPL-2.0-or-later
module pkgcore

import crypto.sha256

struct HashReadOptions {
	exact bool
	bytes u64
	mode u32 // zero permits any regular-file mode, as required for cache objects
	checkpoint fn (string, string) ! = mirror_no_checkpoint
}

pub fn hash_file(path string) !string {
	return hash_file_with(path, HashReadOptions{})
}

pub fn verified_file(path string, payload Payload) bool {
	return verified_file_with(path, payload, HashReadOptions{})
}

// The caller owns the captured regular file at offset zero and checks its
// pathname identity before using the authenticated bytes.
pub fn hash_captured_payload(fd int, bytes u64, label string) !string {
	return hash_opened(fd, bytes, label, HashReadOptions{})
}

fn verified_file_with(path string, payload Payload, options HashReadOptions) bool {
	digest := hash_file_with(path, HashReadOptions{ ...options, exact: true, bytes: payload.bytes }) or {
		message := err.msg()
		unsafe { message.free(); err.free() }
		return false
	}
	valid := digest == payload.sha256
	unsafe { digest.free() }
	return valid
}

// Capture type, size and contents through one descriptor. Verification admits
// the signed length before hashing; generic publishing hashes the captured size.
fn hash_file_with(path string, options HashReadOptions) !string {
	if path.contains('\x00') { return error('payload must be a regular file: ${path}') }
	fd := C.open(path.str, C.O_RDONLY | C.O_CLOEXEC | C.O_NOFOLLOW | C.O_NONBLOCK)
	if fd < 0 { return error('cannot open regular payload file: ${path}') }
	defer { C.close(fd) }
	options.checkpoint('opened', path)!
	mut info := C.stat{}
	// These synchronous libc calls never retain the output pointer. Keep their
	// scratch records on the stack in manual-free builds.
	if C.fstat(fd, unsafe { &info }) != 0 || info.st_mode & 0o170000 != 0o100000 || info.st_size < 0 {
		return error('payload must be a regular file: ${path}')
	}
	expected := u64(info.st_size)
	if options.exact && expected != options.bytes {
		return error('payload size differs from authenticated length: ${path}')
	}
	if options.mode != 0 && info.st_mode & 0o7777 != options.mode {
		return error('installed payload permissions differ from the package: ${path}')
	}
	device := u64(info.st_dev)
	inode := u64(info.st_ino)
	options.checkpoint('sized', path)!
	digest := hash_opened(fd, expected, path, options)!
	mut named := C.stat{}
	if C.lstat(path.str, unsafe { &named }) != 0 || named.st_mode & 0o170000 != 0o100000
		|| u64(named.st_dev) != device || u64(named.st_ino) != inode || named.st_size < 0 || u64(named.st_size) != expected
		|| (options.mode != 0 && named.st_mode & 0o7777 != options.mode) {
		unsafe { digest.free() }
		return error('payload path changed while hashing: ${path}')
	}
	return digest
}

// The caller owns a captured regular descriptor positioned at byte zero and
// checks its named identity. Packing uses its captured parent for that check.
fn hash_opened(fd int, expected u64, path string, options HashReadOptions) !string {
	mut hash := sha256.new()
	// Small manifests should not force a 64 KiB allocation for each tiny asset.
	// Keep one byte for the EOF sentinel even when the admitted file is empty.
	buffer_size := if expected == 0 { 1 } else if expected < 64 * 1024 { int(expected) } else { 64 * 1024 }
	mut buffer := []u8{len: buffer_size}
	defer {
		unsafe { buffer.free(); hash.free(); free(hash) }
	}
	mut done := u64(0)
	for done < expected {
		remaining := expected - done
		amount := if remaining < u64(buffer.len) { int(remaining) } else { buffer.len }
		count := C.read(fd, buffer.data, uint(amount))
		if count < 0 && C.errno == C.EINTR { continue }
		if count < 0 { return error('cannot read payload: ${path}') }
		if count == 0 { return error('payload changed size while hashing: ${path}') }
		hash.write(buffer[..int(count)])!
		done += u64(count)
		options.checkpoint('block', path)!
	}
	// Do not follow a growing file to EOF. Read at most its admitted length plus
	// one sentinel, then recheck both the descriptor and its named identity.
	for {
		count := C.read(fd, buffer.data, 1)
		if count < 0 && C.errno == C.EINTR { continue }
		if count < 0 { return error('cannot read payload: ${path}') }
		if count != 0 { return error('payload changed size while hashing: ${path}') }
		break
	}
	options.checkpoint('read', path)!
	mut info := C.stat{}
	if C.fstat(fd, unsafe { &info }) != 0 || info.st_mode & 0o170000 != 0o100000
		|| info.st_size < 0 || u64(info.st_size) != expected
		|| (options.mode != 0 && info.st_mode & 0o7777 != options.mode) {
		return error('payload changed size while hashing: ${path}')
	}
	mut digest := []u8{len: sha256.size}
	hash.checksum_into(mut digest)
	result := digest.hex()
	unsafe { digest.free() }
	return result
}
