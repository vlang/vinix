// SPDX-License-Identifier: GPL-2.0-or-later
module main

import crypto.rand
import json2
import os
import tools.packages.pkgcore
import trialboot

const boot_receipt_limit = 4096

struct BootInventory {
	image BootInventoryImage @[required]
}

struct BootInventoryImage {
	members []BootMember @[required]
}

struct BootMember {
	path   string @[required]
	type   string @[required]
	sha256 string
}

struct BootCheck {
	format  int = 1
	review  Review
	receipt trialboot.Receipt
}

fn new_boot_challenge() !string {
	return rand.bytes(32)!.hex()
}

fn read_boot_receipt(path string) !trialboot.Receipt {
	return json2.decode[trialboot.Receipt](read_receipt_bytes(path)!) or {
		return error('invalid trial boot receipt')
	}
}

fn read_receipt_bytes(path string) !string {
	if path == '' || path.contains('\x00') { return error('expected a boot receipt file') }
	input := open_stage_input(C.AT_FDCWD, StageAsset{path, boot_receipt_limit, false})!
	defer { C.close(input.fd) }
	mut data := [boot_receipt_limit + 1]u8{}
	mut length := 0
	for length <= int(input.bytes) {
		count := C.read(input.fd, unsafe { &data[0] + length }, u32(int(input.bytes) + 1 - length))
		if count < 0 && C.errno == C.EINTR { continue }
		if count < 0 { return error('cannot read the boot receipt: ${os.last_error()}') }
		if count == 0 { break }
		length += int(count)
	}
	if length != int(input.bytes) { return error('boot receipt size changed while reading') }
	return unsafe { tos(&data[0], length).clone() }
}

fn verify_boot_receipt(receipt trialboot.Receipt, challenge string, architecture string, tag string,
	inventory string) ! {
	if receipt.format != 1 || receipt.challenge != challenge {
		return error('trial boot receipt format or challenge differs')
	}
	if receipt.root != 'tmpfs' || receipt.architecture != architecture || receipt.release != tag {
		return error('trial boot receipt does not report the selected live release and architecture')
	}
	verify_boot_members(receipt, inventory, 'trial boot')!
}

fn verify_boot_members(receipt trialboot.Receipt, inventory string, label string) ! {
	manifest := json2.decode[BootInventory](inventory) or {
		return error('signed image inventory does not contain ${label} measurements')
	}
	wanted := {
		trialboot.release_path:  receipt.release_sha256
		trialboot.image_id_path: receipt.image_id_sha256
		trialboot.init_path:     receipt.init_sha256
	}
	mut seen := map[string]bool{}
	for member in manifest.image.members {
		digest := wanted[member.path] or { continue }
		if member.path in seen || member.type != 'file' || !pkgcore.digest_valid(member.sha256) {
			return error('invalid signed ${label} member ${member.path}')
		}
		if digest != member.sha256 {
			return error('${label} measurement differs for ${member.path}')
		}
		seen[member.path] = true
	}
	if seen.len != wanted.len {
		return error('signed image inventory is missing a ${label} member')
	}
}

fn check_boot(request Request, fingerprint string, challenge string, path string) !BootCheck {
	if !pkgcore.digest_valid(challenge) { return error('invalid expected trial boot challenge') }
	receipt := read_boot_receipt(path)!
	suffix := target_suffix(request.architecture)!
	image_name := 'vinix-${suffix}.iso'
	parent, bank, current := open_media_bank(request, fingerprint, image_name, C.LOCK_SH,
		update_stage_stopped)!
	defer { C.close(parent) }
	generation := media_generation_prefix + fingerprint
	if current.target != generation + '/' + image_name {
		return error('boot.iso does not select the approved generation')
	}
	media := review_media_generation(parent, bank, request, fingerprint, image_name)!
	defer { media.close() }
	verify_boot_receipt(receipt, challenge, request.architecture, request.expected_tag, media.inventory)!
	stamp := media_iso_stamp(media.directory, media.image) or { return error('staged trial media ISO changed during boot validation') }
	if !cache_name_matches(parent, C.AT_FDCWD, request.directory)
		|| !cache_name_matches(media.directory, parent, generation) || stamp != media.stamp
		|| media_link(parent, media_name)! != current {
		return error('trial media changed during boot validation')
	}
	return BootCheck{ review: media.review, receipt: receipt }
}
