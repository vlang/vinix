// SPDX-License-Identifier: GPL-2.0-or-later
@[has_globals]
module main

import crypto.rand
import os
import sync.stdatomic
import tools.packages.pkgcore
import tools.releasesignature

#include <errno.h>
#include <fcntl.h>
#include <stdio.h>
#include <sys/stat.h>
#include <unistd.h>

$if linux {
	#include <sys/syscall.h>
}

fn C.open(&char, int, ...int) int
fn C.openat(int, &char, int, ...int) int
fn C.mkdirat(int, &char, u32) int
fn C.unlinkat(int, &char, int) int
fn C.fstat(int, &C.stat) int
fn C.fstatat(int, &char, &C.stat, int) int
fn C.fchmod(int, u32) int
fn C.fsync(int) int
fn C.read(int, voidptr, uint) int
fn C.write(int, voidptr, uint) int
fn C.close(int) int
fn C.geteuid() int
fn C.renameatx_np(int, &char, int, &char, u32) int
fn C.syscall(i64, ...voidptr) i64

const pending_prefix = '.vinix-update-'
const directory_flags = C.O_RDONLY | C.O_DIRECTORY | C.O_CLOEXEC | C.O_NOFOLLOW

__global stage_interrupted = u64(0)

struct StageAsset {
	name  string
	limit u64
	exact bool
}

struct StageInput {
	name  string
	fd    int
	bytes u64
}

fn stop_update_stage(_signal os.Signal) {
	stdatomic.store_u64(&stage_interrupted, 1)
}

fn update_stage_stopped() bool {
	return stdatomic.load_u64(&stage_interrupted) != 0
}

fn check_stage_cancellation(cancel fn () bool) ! {
	if cancel() { return error('system update staging was cancelled') }
}

fn cache_name_matches(directory int, parent int, name string) bool {
	mut opened := C.stat{}
	mut named := C.stat{}
	return C.fstat(directory, unsafe { &opened }) == 0
		&& C.fstatat(parent, name.str, unsafe { &named }, C.AT_SYMLINK_NOFOLLOW) == 0
		&& named.st_mode & 0o170000 == 0o040000 && opened.st_dev == named.st_dev
		&& opened.st_ino == named.st_ino && opened.st_uid == u32(C.geteuid())
		&& opened.st_mode & 0o022 == 0
}

fn new_update_cache(parent int) !(int, string) {
	for _ in 0 .. 16 {
		name := pending_prefix + rand.bytes(16)!.hex()
		if C.mkdirat(parent, name.str, 0o700) != 0 {
			if C.errno == C.EEXIST { continue }
			return error('cannot create private system update stage: ${os.last_error()}')
		}
		directory := C.openat(parent, name.str, directory_flags)
		if directory < 0 {
			cause := os.last_error()
			C.unlinkat(parent, name.str, C.AT_REMOVEDIR)
			return error('cannot open private system update stage: ${cause}')
		}
		return directory, name
	}
	return error('cannot allocate a unique system update stage')
}

fn remove_update_cache(parent int, directory int, temporary string, path string, inputs []StageInput) {
	if !cache_name_matches(directory, parent, temporary) {
		eprintln('system update staging path changed. Inspect ${path}')
		return
	}
	for input in inputs {
		if C.unlinkat(directory, input.name.str, 0) != 0 && C.errno != C.ENOENT {
			eprintln('cannot remove unpublished ${input.name} from ${path}: ${os.last_error()}')
		}
	}
	if C.unlinkat(parent, temporary.str, C.AT_REMOVEDIR) != 0 {
		eprintln('cannot remove unpublished system update stage ${path}: ${os.last_error()}')
	}
}

fn open_stage_input(source int, asset StageAsset) !StageInput {
	fd := C.openat(source, asset.name.str, C.O_RDONLY | C.O_CLOEXEC | C.O_NOFOLLOW | C.O_NONBLOCK)
	if fd < 0 { return error('cannot open regular update asset ${asset.name}: ${os.last_error()}') }
	mut info := C.stat{}
	if C.fstat(fd, unsafe { &info }) != 0 || info.st_mode & 0o170000 != 0o100000 || info.st_size < 0
		|| u64(info.st_size) > asset.limit || (asset.exact && u64(info.st_size) != asset.limit) {
		C.close(fd)
		return error('update asset ${asset.name} must be a regular file of the reviewed size')
	}
	return StageInput{asset.name, fd, u64(info.st_size)}
}

fn flush_cache_entry(fd int) ! {
	for C.fsync(fd) != 0 {
		if C.errno != C.EINTR { return os.error_posix() }
	}
}

fn set_private_mode(fd int, mode u32) ! {
	if C.fchmod(fd, mode) != 0 { return os.error_posix() }
	mut info := C.stat{}
	if C.fstat(fd, unsafe { &info }) != 0 { return os.error_posix() }
	if info.st_uid != u32(C.geteuid()) || info.st_mode & 0o7777 != mode {
		return error('storage did not apply the requested private ownership and permissions')
	}
}

fn copy_update_asset(directory int, input StageInput, cancel fn () bool) ! {
	output := C.openat(directory, input.name.str, C.O_WRONLY | C.O_CREAT | C.O_EXCL | C.O_NOFOLLOW | C.O_CLOEXEC, 0o600)
	if output < 0 {
		return error('cannot create staged ${input.name}: ${os.last_error()}')
	}
	defer { C.close(output) }
	set_private_mode(output, 0o600) or { return error('cannot set staged ${input.name} permissions: ${err}') }
	mut buffer := [64 * 1024]u8{}
	mut remaining := input.bytes
	for {
		check_stage_cancellation(cancel)!
		// Read one extra byte after the admitted length to refuse a growing input.
		amount := if remaining == 0 {
			u32(1)
		} else if remaining < u64(buffer.len) {
			u32(remaining)
		} else {
			u32(buffer.len)
		}
		count := C.read(input.fd, unsafe { &buffer[0] }, amount)
		if count < 0 && C.errno == C.EINTR { continue }
		if count < 0 { return error('cannot read ${input.name}: ${os.last_error()}') }
		if (count == 0 && remaining != 0) || u64(count) > remaining {
			return error('update asset ${input.name} changed size while staging')
		}
		if count == 0 { break }
		mut sent := 0
		for sent < int(count) {
			written := C.write(output, unsafe { &buffer[0] + sent }, u32(count - sent))
			if written < 0 && C.errno == C.EINTR { continue }
			if written <= 0 {
				return error('cannot write staged ${input.name}: ${os.last_error()}')
			}
			sent += int(written)
		}
		remaining -= u64(count)
	}
	flush_cache_entry(output) or { return error('cannot flush staged ${input.name}: ${err}') }
}

fn publish_update_cache(parent int, temporary string, name string) ! {
	mut result := -1
	$if macos {
		result = C.renameatx_np(parent, temporary.str, parent, name.str, C.RENAME_EXCL)
	} $else $if linux {
		result = int(C.syscall(i64(C.SYS_renameat2), parent, temporary.str, parent, name.str, u32(1)))
	} $else {
		return error('atomic system update staging is unsupported on this platform')
	}
	if result != 0 {
		return error('cannot publish system update cache at a new name: ${os.last_error()}')
	}
}

fn stage(request Request, fingerprint string, target string, cancel fn () bool) !Review {
	if target == '' || target.contains('\x00') || request.directory == '' || request.directory.contains('\x00') {
		return error('system update staging requires valid source and cache paths')
	}
	split := target.last_index('/') or { -1 }
	name := target[split + 1..]
	if name in ['', '.', '..']! || name.starts_with(pending_prefix) {
		return error('system update staging requires a new cache directory name')
	}
	parent_text := if split < 0 { '.' } else { target[..split].trim_right('/') }
	parent_path := if parent_text == '' { '/' } else { parent_text }
	parent := C.open(parent_path.str, directory_flags)
	if parent < 0 { return error('cannot open system update cache parent: ${os.last_error()}') }
	defer { C.close(parent) }
	if !cache_name_matches(parent, C.AT_FDCWD, parent_path) {
		return error('system update cache parent must be owned by the caller and protected from other writers')
	}
	canonical_parent := os.real_path(parent_path)
	if !cache_name_matches(parent, C.AT_FDCWD, canonical_parent) {
		return error('system update cache parent path changed during preparation')
	}
	mut existing := C.stat{}
	if C.fstatat(parent, name.str, unsafe { &existing }, C.AT_SYMLINK_NOFOLLOW) == 0 {
		return error('system update cache destination already exists')
	}
	if C.errno != C.ENOENT {
		return error('cannot inspect system update cache destination: ${os.last_error()}')
	}

	check_stage_cancellation(cancel)!
	// Authenticate identity and admitted sizes first. Check the full ISO only
	// from the staged bytes, avoiding an extra read of the source ISO.
	approved := review_candidate_metadata(request)!
	confirm_review(approved, fingerprint)!
	source := C.open(request.directory.str, directory_flags)
	if source < 0 { return error('cannot open system update source directory: ${os.last_error()}') }
	defer { C.close(source) }
	candidate := approved.candidate
	mut assets := [
		StageAsset{'SHA256SUMS', u64(pkgcore.max_metadata), false},
		StageAsset{releasesignature.signature_name, 32 * 1024, false},
		StageAsset{candidate.inventory.name, candidate.inventory.bytes, true},
	]
	if receipt := candidate.package_receipt {
		assets << StageAsset{receipt.name, receipt.bytes, true}
	}
	assets << StageAsset{candidate.image.name, candidate.image.bytes, true}
	mut inputs := []StageInput{cap: assets.len}
	defer {
		for input in inputs {
			C.close(input.fd)
		}
	}
	mut needed := u64(0)
	for asset in assets {
		input := open_stage_input(source, asset)!
		inputs << input
		needed += input.bytes
	}
	available := pkgcore.free_bytes(canonical_parent)!
	if available < needed {
		return error('insufficient disk space for the approved cache. Need ${needed} bytes and have ${available} bytes available')
	}
	check_stage_cancellation(cancel)!

	directory, temporary := new_update_cache(parent)!
	pending_path := os.join_path(canonical_parent, temporary)
	mut published := false
	defer {
		if !published { remove_update_cache(parent, directory, temporary, pending_path, inputs) }
		C.close(directory)
	}
	set_private_mode(directory, 0o700) or { return error('cannot set private system update stage permissions: ${err}') }
	for input in inputs {
		copy_update_asset(directory, input, cancel)!
	}
	check_stage_cancellation(cancel)!
	if !cache_name_matches(directory, C.AT_FDCWD, pending_path) {
		return error('private system update stage path changed during preparation')
	}
	staged := review(Request{ ...request, directory: pending_path })!
	confirm_review(staged, fingerprint)!
	flush_cache_entry(directory) or { return error('cannot flush private system update stage: ${err}') }
	if !cache_name_matches(parent, C.AT_FDCWD, parent_path) || !cache_name_matches(directory, parent, temporary) {
		return error('system update cache path changed before publication')
	}
	check_stage_cancellation(cancel)!
	publish_update_cache(parent, temporary, name)!
	published = true
	flush_cache_entry(parent) or {
		return error('cache published at ${target}, but its parent directory could not be flushed. Check storage and verify the cache: ${err}')
	}
	if !cache_name_matches(directory, C.AT_FDCWD, target) {
		return error('system update cache published in the captured directory, but the destination path changed. Inspect the cache before retrying')
	}
	return staged
}
