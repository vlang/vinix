// SPDX-License-Identifier: GPL-2.0-or-later
module main

import desktop.diagnosticlog
import json2
import os
import tools.packages.pkgcore
import trialboot

struct InstalledCheck {
	format  int = 1
	review  Review
	receipt trialboot.InstalledReceipt
}

struct InstalledReadyCheck {
	format  int = 1
	review  Review
	receipt trialboot.InstalledReadyReceipt
}

struct InstalledHealthCheck {
	format  int = 1
	review  Review
	receipt trialboot.InstalledReadyReceipt
	health  diagnosticlog.DesktopHealthReceipt
}

fn verify_installed_receipt(receipt trialboot.InstalledReceipt, challenge string, esp string,
	architecture string, tag string, inventory string) ! {
	measurement := receipt.measurement
	if measurement.format != 1 || measurement.challenge != challenge {
		return error('installed boot receipt format or challenge differs')
	}
	if measurement.root != 'ext2' || measurement.architecture != architecture || measurement.release != tag {
		return error('installed boot receipt does not report the approved release and architecture')
	}
	if !trialboot.valid_guid(receipt.slot.disk_guid) || !trialboot.valid_guid(receipt.slot.root_guid)
		|| receipt.slot.esp_guid != esp || receipt.slot.disk_guid == esp || receipt.slot.root_guid == esp
		|| receipt.slot.disk_guid == receipt.slot.root_guid {
		return error('installed boot receipt does not identify the expected EFI partition and prepared root')
	}
	verify_boot_members(measurement, inventory, 'installed boot')!
}

fn check_installed_measurement(request Request, fingerprint string, challenge string, expected_esp string,
	receipt trialboot.InstalledReceipt) !InstalledCheck {
	if !pkgcore.digest_valid(challenge) { return error('invalid expected installed boot challenge') }
	esp := expected_esp.to_lower()
	if !trialboot.valid_guid(esp) { return error('expected the EFI partition GPT UUID') }
	media := open_installed_media(request, fingerprint)!
	defer { media.close() }
	return verify_installed_measurement(request, media, challenge, esp, receipt)
}

fn open_installed_media(request Request, fingerprint string) !ReviewedMedia {
	target_suffix(request.architecture)!
	if request.directory == '' || request.directory.contains('\x00') {
		return error('installed verification requires a private staged cache')
	}
	directory := C.open(request.directory.str, directory_flags)
	if directory < 0 { return error('cannot open installed image cache: ${os.last_error()}') }
	return review_staged_cache(directory, request.directory, request, fingerprint)
}

fn verify_installed_measurement(request Request, media ReviewedMedia, challenge string, esp string,
	receipt trialboot.InstalledReceipt) !InstalledCheck {
	verify_installed_receipt(receipt, challenge, esp, request.architecture, request.expected_tag,
		media.inventory)!
	check_installed_media_stamp(media, request.directory)!
	return InstalledCheck{review: media.review, receipt: receipt}
}

fn check_installed_media_stamp(media ReviewedMedia, cache string) ! {
	stamp := media_iso_stamp(media.directory, media.image) or {
		return error('staged ISO changed during installed boot verification')
	}
	if stamp != media.stamp || !cache_name_matches(media.directory, C.AT_FDCWD, cache) {
		return error('staged cache changed during installed boot verification')
	}
}

fn check_installed(request Request, fingerprint string, challenge string, expected_esp string,
	path string) !InstalledCheck {
	receipt := json2.decode[trialboot.InstalledReceipt](read_receipt_bytes(path)!) or {
		return error('invalid installed boot receipt')
	}
	return check_installed_measurement(request, fingerprint, challenge, expected_esp, receipt)
}

fn verify_ready_boot(receipt trialboot.InstalledReadyReceipt, previous_boot string) ! {
	if !diagnosticlog.valid_boot_id(previous_boot) {
		return error('expected the previous kernel boot UUID')
	}
	if receipt.format != 1 || receipt.condition != trialboot.desktop_ready_condition
		|| !diagnosticlog.valid_boot_id(receipt.boot_id) {
		return error('invalid installed readiness evidence')
	}
	if receipt.boot_id == previous_boot {
		return error('installed readiness receipt reports the previous boot UUID')
	}
}

fn read_installed_ready(path string, previous_boot string) !trialboot.InstalledReadyReceipt {
	receipt := json2.decode[trialboot.InstalledReadyReceipt](read_receipt_bytes(path)!) or {
		return error('invalid installed readiness receipt')
	}
	verify_ready_boot(receipt, previous_boot)!
	return receipt
}

fn check_installed_ready(request Request, fingerprint string, challenge string, expected_esp string,
	previous_boot string, path string) !InstalledReadyCheck {
	receipt := read_installed_ready(path, previous_boot)!
	checked := check_installed_measurement(request, fingerprint, challenge, expected_esp,
		receipt.installed)!
	return InstalledReadyCheck{review: checked.review, receipt: receipt}
}

fn verify_installed_health(receipt diagnosticlog.DesktopHealthReceipt, ready trialboot.InstalledReadyReceipt,
	challenge string) ! {
	if !diagnosticlog.valid_health_challenge(challenge) || challenge == ready.installed.measurement.challenge {
		return error('expected a fresh desktop health challenge distinct from the boot challenge')
	}
	if receipt.format != 1 || receipt.challenge != challenge {
		return error('desktop health receipt format or challenge differs')
	}
	if receipt.boot_id != ready.boot_id {
		return error('desktop health and installed readiness receipts report different boot UUIDs')
	}
	match receipt.state {
		'responsive' {}
		'starting', 'stalled', 'unavailable' { return error('desktop health reported ${receipt.state}') }
		else { return error('unknown desktop health receipt state') }
	}
}

fn check_installed_health(request Request, fingerprint string, challenge string, expected_esp string,
	previous_boot string, ready_path string, health_challenge string, health_path string) !InstalledHealthCheck {
	ready := read_installed_ready(ready_path, previous_boot)!
	health := json2.decode[diagnosticlog.DesktopHealthReceipt](read_receipt_bytes(health_path)!) or {
		return error('invalid desktop health receipt')
	}
	verify_installed_health(health, ready, health_challenge)!
	checked := check_installed_measurement(request, fingerprint, challenge, expected_esp, ready.installed)!
	return InstalledHealthCheck{review: checked.review, receipt: ready, health: health}
}
