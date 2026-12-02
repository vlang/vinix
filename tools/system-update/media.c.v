// SPDX-License-Identifier: GPL-2.0-or-later
module main

import crypto.rand
import os
import tools.packages.pkgcore

#include <sys/file.h>

$if macos {
	#define vinix_media_mtime_nsec(s) ((s)->st_mtimespec.tv_nsec)
	#define vinix_media_ctime_nsec(s) ((s)->st_ctimespec.tv_nsec)
} $else {
	#define vinix_media_mtime_nsec(s) ((s)->st_mtim.tv_nsec)
	#define vinix_media_ctime_nsec(s) ((s)->st_ctim.tv_nsec)
}

fn C.flock(int, int) int
fn C.readlinkat(int, &char, voidptr, uint) int
fn C.renameat(int, &char, int, &char) int
fn C.symlinkat(&char, int, &char) int
fn C.vinix_media_mtime_nsec(&C.stat) i64
fn C.vinix_media_ctime_nsec(&C.stat) i64

const media_name = 'boot.iso'
const media_generation_prefix = 'generation-'
const media_temporary_prefix = '.vinix-media-'

struct MediaLink {
	target string
	device u64
	inode  u64
}

struct MediaSelection {
	format          int = 1
	path            string
	target          string
	previous_target string
	review          Review
}

struct ReviewedMedia {
	directory int
	image     StageInput
	stamp     [4]i64
	review    Review
	inventory string
}

fn (media ReviewedMedia) close() {
	C.close(media.image.fd)
	C.close(media.directory)
}

fn media_private_directory(fd int) bool {
	mut stat := C.stat{}
	return C.fstat(fd, unsafe { &stat }) == 0 && stat.st_uid == u32(C.geteuid())
		&& stat.st_mode & 0o7777 == 0o700
}

fn media_link(parent int, name string) !MediaLink {
	mut stat := C.stat{}
	if C.fstatat(parent, name.str, unsafe { &stat }, C.AT_SYMLINK_NOFOLLOW) != 0 {
		if C.errno == C.ENOENT { return MediaLink{} }
		return error('cannot inspect trial media link: ${os.last_error()}')
	}
	if stat.st_mode & 0o170000 != 0o120000 || stat.st_uid != u32(C.geteuid()) || stat.st_nlink != 1 {
		return error('${name} is not a trial media link owned by the caller')
	}
	mut buffer := [128]u8{}
	count := C.readlinkat(parent, name.str, unsafe { &buffer[0] }, uint(buffer.len))
	if count <= 0 || count >= buffer.len { return error('cannot read trial media link') }
	return MediaLink{unsafe { tos(&buffer[0], count).clone() }, u64(stat.st_dev), u64(stat.st_ino)}
}

fn media_link_target_valid(target string, image_name string) bool {
	if target == '' { return true }
	prefix_len := media_generation_prefix.len
	return target.len == prefix_len + 65 + image_name.len
		&& target.starts_with(media_generation_prefix) && target.ends_with('/' + image_name)
		&& pkgcore.digest_valid(target[prefix_len..prefix_len + 64])
}

fn prepare_media_link(parent int, target string) !string {
	for _ in 0 .. 16 {
		name := media_temporary_prefix + rand.bytes(16)!.hex()
		if C.symlinkat(target.str, parent, name.str) == 0 { return name }
		if C.errno != C.EEXIST {
			return error('cannot prepare trial media link: ${os.last_error()}')
		}
	}
	return error('cannot allocate a unique trial media link')
}

fn media_iso_stamp(directory int, image StageInput) ?[4]i64 {
	mut opened := C.stat{}
	mut named := C.stat{}
	if C.fstat(image.fd, unsafe { &opened }) != 0
		|| C.fstatat(directory, image.name.str, unsafe { &named }, C.AT_SYMLINK_NOFOLLOW) != 0
		|| opened.st_dev != named.st_dev || opened.st_ino != named.st_ino
		|| named.st_mode & 0o177777 != 0o100600 || named.st_nlink != 1
		|| named.st_uid != u32(C.geteuid()) || named.st_size != i64(image.bytes) {
		return none
	}
	return [named.st_mtime, C.vinix_media_mtime_nsec(&named), named.st_ctime,
		C.vinix_media_ctime_nsec(&named)]!
}

fn open_media_bank(request Request, fingerprint string, image_name string, lock_kind int,
	cancel fn () bool) !(int, string, MediaLink) {
	if request.directory == '' || request.directory.contains('\x00') || !pkgcore.digest_valid(fingerprint) {
		return error('trial media requires a private directory and an approved fingerprint')
	}
	parent := C.open(request.directory.str, directory_flags)
	if parent < 0 { return error('cannot open trial media directory: ${os.last_error()}') }
	mut ready := false
	defer { if !ready { C.close(parent) } }
	if !media_private_directory(parent) {
		return error('trial media directory must be mode 0700 and owned by the caller')
	}
	// Every selector serializes against the same private directory inode.
	for C.flock(parent, lock_kind) != 0 {
		if C.errno != C.EINTR {
			return error('cannot lock trial media directory: ${os.last_error()}')
		}
		if cancel() { return error('trial media selection was cancelled') }
	}
	bank := os.real_path(request.directory)
	if !cache_name_matches(parent, C.AT_FDCWD, bank) {
		return error('trial media directory changed')
	}
	previous := media_link(parent, media_name)!
	if !media_link_target_valid(previous.target, image_name) {
		return error('existing boot.iso does not select a generation for this architecture')
	}
	if cancel() { return error('trial media selection was cancelled') }
	ready = true
	return parent, bank, previous
}

fn review_media_generation(parent int, bank string, request Request, fingerprint string) !ReviewedMedia {
	generation := media_generation_prefix + fingerprint
	directory := C.openat(parent, generation.str, directory_flags)
	if directory < 0 {
		return error('cannot open staged trial media generation: ${os.last_error()}')
	}
	return review_staged_cache(directory, os.join_path(bank, generation), request, fingerprint)
}

// Take ownership of the opened directory and return it with the verified ISO.
fn review_staged_cache(directory int, cache string, request Request, fingerprint string) !ReviewedMedia {
	mut ready := false
	defer { if !ready { C.close(directory) } }
	if !media_private_directory(directory) {
		return error('system image requires a private staged cache')
	}
	if !cache_name_matches(directory, C.AT_FDCWD, cache) {
		return error('staged system image cache path changed')
	}
	result, inventory := review_candidate_inventory(Request{ ...request, directory: cache })!
	confirm_review(result, fingerprint)!
	asset := result.candidate.image
	image := open_stage_input(directory, StageAsset{asset.name, asset.bytes, true})!
	defer { if !ready { C.close(image.fd) } }
	stamp := media_iso_stamp(directory, image) or { return error('staged system image ISO must be private') }
	digest := pkgcore.hash_captured_payload(image.fd, image.bytes, image.name) or {
		return error('staged ISO must match the signed image inventory: ${err.msg()}')
	}
	if digest != asset.sha256 {
		return error('staged ISO must match the signed image inventory')
	}
	current := media_iso_stamp(directory, image) or { return error('staged system image changed while hashing') }
	if current != stamp || !cache_name_matches(directory, C.AT_FDCWD, cache) {
		return error('staged system image changed while hashing')
	}
	ready = true
	return ReviewedMedia{directory, image, stamp, result, inventory}
}

fn select_media(request Request, fingerprint string, cancel fn () bool) !MediaSelection {
	suffix := target_suffix(request.architecture)!
	image_name := 'vinix-${suffix}.iso'
	parent, bank, previous := open_media_bank(request, fingerprint, image_name, C.LOCK_EX, cancel)!
	defer { C.close(parent) }
	media := review_media_generation(parent, bank, request, fingerprint)!
	defer { media.close() }
	generation := media_generation_prefix + fingerprint
	target := generation + '/' + image_name
	selection := MediaSelection{
		path:            os.join_path(bank, media_name)
		target:          target
		previous_target: previous.target
		review:          media.review
	}
	temporary := prepare_media_link(parent, target)!
	prepared := media_link(parent, temporary)!
	defer {
		current := media_link(parent, temporary) or { MediaLink{} }
		if current == prepared && prepared.target == target {
			C.unlinkat(parent, temporary.str, 0)
		}
	}
	flush_cache_entry(parent) or { return error('cannot flush temporary trial media link: ${err}') }
	if cancel() { return error('trial media selection was cancelled') }
	current_stamp := media_iso_stamp(media.directory, media.image) or { return error('staged trial media ISO changed before selection') }
	if !cache_name_matches(parent, C.AT_FDCWD, request.directory)
		|| !cache_name_matches(media.directory, parent, generation) || current_stamp != media.stamp
		|| media_link(parent, temporary)! != prepared || prepared.target != target
		|| media_link(parent, media_name)! != previous {
		return error('trial media changed before selection')
	}
	if previous.target == '' {
		publish_update_cache(parent, temporary, media_name)!
	} else if C.renameat(parent, temporary.str, parent, media_name.str) != 0 {
		return error('cannot replace the trial media selector: ${os.last_error()}')
	}
	flush_cache_entry(parent) or {
		return error('trial media selected at ${selection.path}, but its directory failed to flush. Check storage and reselect an approved generation: ${err}')
	}
	if !cache_name_matches(parent, C.AT_FDCWD, bank) || media_link(parent, media_name)!.target != target {
		return error('trial media selected in the captured directory, but its path changed')
	}
	return selection
}
