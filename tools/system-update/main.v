// SPDX-License-Identifier: GPL-2.0-or-later
module main

import crypto.sha256
import json2
import os
import strconv
import time
import tools.packages.pkgcore
import tools.releasesignature

const repository = 'vlang/vinix'
const usage = 'Usage\n  vinix-system-update review DIRECTORY ALLOWED_SIGNERS ARCH INSTALLED_TAG EXPECTED_TAG EXPECTED_COMMIT\n  vinix-system-update check FINGERPRINT DIRECTORY ALLOWED_SIGNERS ARCH INSTALLED_TAG EXPECTED_TAG EXPECTED_COMMIT\n  vinix-system-update stage FINGERPRINT DIRECTORY ALLOWED_SIGNERS ARCH INSTALLED_TAG EXPECTED_TAG EXPECTED_COMMIT NEW_CACHE_DIR\n  vinix-system-update select-media FINGERPRINT MEDIA_DIR ALLOWED_SIGNERS ARCH REVIEW_BASE_TAG EXPECTED_TAG EXPECTED_COMMIT\n  vinix-system-update boot-challenge\n  vinix-system-update check-boot FINGERPRINT MEDIA_DIR ALLOWED_SIGNERS ARCH REVIEW_BASE_TAG EXPECTED_TAG EXPECTED_COMMIT CHALLENGE RECEIPT\n  vinix-system-update check-installed FINGERPRINT CACHE_DIR ALLOWED_SIGNERS ARCH REVIEW_BASE_TAG EXPECTED_TAG EXPECTED_COMMIT CHALLENGE ESP_PARTUUID RECEIPT\n  vinix-system-update check-installed-ready FINGERPRINT CACHE_DIR ALLOWED_SIGNERS ARCH REVIEW_BASE_TAG EXPECTED_TAG EXPECTED_COMMIT CHALLENGE ESP_PARTUUID PREVIOUS_BOOT_ID RECEIPT\n  vinix-system-update check-installed-health FINGERPRINT CACHE_DIR ALLOWED_SIGNERS ARCH REVIEW_BASE_TAG EXPECTED_TAG EXPECTED_COMMIT BOOT_CHALLENGE ESP_PARTUUID PREVIOUS_BOOT_ID READY_RECEIPT HEALTH_CHALLENGE HEALTH_RECEIPT\n  vinix-system-update observe-installed-health FINGERPRINT CACHE_DIR ALLOWED_SIGNERS ARCH REVIEW_BASE_TAG EXPECTED_TAG EXPECTED_COMMIT BOOT_CHALLENGE ESP_PARTUUID PREVIOUS_BOOT_ID READY_RECEIPT FLEET_INVENTORY HOST\n  vinix-system-update observe-installed-health-ssh FINGERPRINT CACHE_DIR ALLOWED_SIGNERS ARCH REVIEW_BASE_TAG EXPECTED_TAG EXPECTED_COMMIT BOOT_CHALLENGE ESP_PARTUUID PREVIOUS_BOOT_ID FLEET_INVENTORY HOST READINESS_SECONDS\n  vinix-system-update confirm-managed-trial FINGERPRINT CACHE_DIR ALLOWED_SIGNERS x86_64 REVIEW_BASE_TAG EXPECTED_TAG EXPECTED_COMMIT VM_STATE READY_RECEIPT FLEET_INVENTORY HOST\n  vinix-system-update confirm-managed-trial-ssh FINGERPRINT CACHE_DIR ALLOWED_SIGNERS x86_64 REVIEW_BASE_TAG EXPECTED_TAG EXPECTED_COMMIT VM_STATE FLEET_INVENTORY HOST\n  vinix-system-update stage-healthy-promotion FINGERPRINT CACHE_DIR ALLOWED_SIGNERS x86_64 REVIEW_BASE_TAG EXPECTED_TAG EXPECTED_COMMIT BOOT_CHALLENGE ESP_PARTUUID PREVIOUS_BOOT_ID READY_RECEIPT FLEET_INVENTORY HOST PROMOTION_FINGERPRINT OVMF_VARS CURRENT_ESP NEW_VARS\n  vinix-system-update select-healthy-promotion FINGERPRINT CACHE_DIR ALLOWED_SIGNERS x86_64 REVIEW_BASE_TAG EXPECTED_TAG EXPECTED_COMMIT BOOT_CHALLENGE ESP_PARTUUID PREVIOUS_BOOT_ID READY_RECEIPT FLEET_INVENTORY HOST PROMOTION_FINGERPRINT TEMPLATE_BANK EXPECTED_TEMPLATE_SHA256 CURRENT_ESP\n'

struct Request {
	directory     string
	signers       string
	architecture  string
	installed_tag string
	expected_tag  string
	commit        string
}

struct ReleaseVersion {
	channel string
	date    string
	serial  u64
}

struct Asset {
	name   string @[required]
	bytes  u64    @[required]
	sha256 string @[required]
}

struct Source {
	repository string @[required]
	commit     string @[required]
}

struct Image {
	iso                    Asset  @[required]
	installed_release      string @[required]
	signed_package_receipt ?Asset
}

// The versioned release inventory carries additional fields for provenance.
// This reviewer consumes the target identity and complete-asset bindings.
struct Inventory {
	format       int    @[required]
	tag          string @[required]
	channel      string @[required]
	architecture string @[required]
	source       Source @[required]
	image        Image  @[required]
}

struct Candidate {
	repository       string
	architecture     string
	installed_tag    string
	candidate_tag    string
	channel          string
	source_commit    string
	checksums_sha256 string
	signers_sha256   string
	image            Asset
	inventory        Asset
	package_receipt  ?Asset @[omitempty]
}

struct Review {
	format      int = 1
	candidate   Candidate
	fingerprint string
}

fn decimal(text string) bool {
	return text.len > 0 && text.bytes().all(it >= `0` && it <= `9`)
}

fn release_version(tag string) !ReleaseVersion {
	channel, rest := if tag.starts_with('iso-preview-') {
		'preview', tag['iso-preview-'.len..]
	} else if tag.starts_with('iso-') {
		'stable', tag['iso-'.len..]
	} else {
		return error('expected a dated stable or preview ISO release tag')
	}
	if rest.len < 10 || rest.len > 21 || rest[4] != `-` || rest[7] != `-`
		|| !decimal(rest[..4]) || !decimal(rest[5..7]) || !decimal(rest[8..10]) {
		return error('expected a dated stable or preview ISO release tag')
	}
	year := rest[..4].int()
	month := rest[5..7].int()
	day := rest[8..10].int()
	last_day := time.days_in_month(month, year) or { return error('invalid release date') }
	if year == 0 || day < 1 || day > last_day { return error('invalid release date') }
	mut serial := u64(1)
	if rest.len > 10 {
		if rest.len == 11 || rest[10] != `-` || rest[11] == `0` || !decimal(rest[11..]) {
			return error('invalid same-day release number')
		}
		serial = strconv.parse_uint(rest[11..], 10, 32) or { return error('invalid same-day release number') }
		if serial < 2 { return error('invalid same-day release number') }
	}
	return ReleaseVersion{channel, rest[..10], serial}
}

fn target_suffix(architecture string) !string {
	return match architecture {
		'x86_64' { 'amd64' }
		'aarch64' { 'arm64' }
		else { error('target architecture must be x86_64 or aarch64') }
	}
}

fn verify_metadata(directory string, name string, verified releasesignature.VerifiedChecksums) !(string, Asset) {
	digest := verified.digest(name) or { return error('${name} is missing from the signed checksums') }
	content := pkgcore.read_metadata(os.join_path(directory, name))!
	if sha256.hexhash(content) != digest {
		return error('${name} differs from the signed checksums')
	}
	return content, Asset{name, u64(content.len), digest}
}

fn verify_package_receipt(request Request, name string, declared Asset, iso Asset, checksums releasesignature.VerifiedChecksums) ! {
	if declared.name != name {
		return error('the image inventory names a different package receipt')
	}
	content, asset := verify_metadata(request.directory, name, checksums)!
	if asset != declared { return error('the package receipt differs from the image inventory') }
	receipt := json2.decode[pkgcore.IsoPackageReceipt](content) or { return error('invalid release package receipt') }
	if receipt.format != 1 || receipt.iso_sha256 != iso.sha256
		|| receipt.architecture != request.architecture {
		return error('package receipt belongs to a different image or architecture')
	}
}

fn review_candidate_inventory(request Request) !(Review, string) {
	suffix := target_suffix(request.architecture)!
	installed := release_version(request.installed_tag)!
	version := release_version(request.expected_tag)!
	if version.channel != installed.channel {
		return error('the candidate belongs to a different release channel')
	}
	if version.date < installed.date || (version.date == installed.date && version.serial <= installed.serial) {
		return error('the candidate must be newer than the installed release')
	}
	checksums := releasesignature.verify_checksums(repository, request.expected_tag, request.commit,
		os.join_path(request.directory, 'SHA256SUMS'),
		os.join_path(request.directory, releasesignature.signature_name), request.signers)!
	text, manifest := verify_metadata(request.directory, 'vinix-image-${suffix}.json', checksums)!
	inventory := json2.decode[Inventory](text) or { return error('invalid release image inventory') }
	if inventory.format != 1 || inventory.tag != request.expected_tag || inventory.channel != version.channel
		|| inventory.architecture != request.architecture || inventory.source.repository != repository
		|| inventory.source.commit != request.commit || inventory.image.installed_release != request.expected_tag {
		return error('image inventory does not identify the expected release and target architecture')
	}
	image := inventory.image.iso
	image_name := 'vinix-${suffix}.iso'
	digest := checksums.digest(image_name) or { return error('${image_name} is missing from the signed checksums') }
	if image.name != image_name || image.bytes == 0 || image.sha256 != digest {
		return error('image inventory and signed ISO checksum disagree')
	}
	receipt_name := 'vinix-packages-${suffix}.json'
	if receipt := inventory.image.signed_package_receipt {
		verify_package_receipt(request, receipt_name, receipt, image, checksums)!
	} else if _ := checksums.digest(receipt_name) {
		return error('the image inventory omits the signed package receipt')
	}
	candidate := Candidate{
		repository:       repository
		architecture:     request.architecture
		installed_tag:    request.installed_tag
		candidate_tag:    request.expected_tag
		channel:          version.channel
		source_commit:    request.commit
		checksums_sha256: checksums.checksums_sha256
		signers_sha256:   checksums.signers_sha256
		image:            image
		inventory:        manifest
		package_receipt:  inventory.image.signed_package_receipt
	}
	return Review{
		candidate:   candidate
		fingerprint: sha256.hexhash('Vinix system update review v1\n' + json2.encode(candidate))
	}, text
}

fn review_candidate_metadata(request Request) !Review {
	result, _ := review_candidate_inventory(request)!
	return result
}

fn review(request Request) !Review {
	result := review_candidate_metadata(request)!
	image := result.candidate.image
	if !pkgcore.verified_file(os.join_path(request.directory, image.name), pkgcore.Payload{
		sha256: image.sha256
		bytes:  image.bytes
	}) {
		return error('ISO bytes or length differ from the signed release inventory')
	}
	return result
}

fn confirm_review(result Review, fingerprint string) ! {
	if result.fingerprint != fingerprint {
		return error('system update review fingerprint differs')
	}
}

fn run(args []string) ! {
	if args.len == 0 || args == ['--help'] {
		print(usage)
		return
	}
	if args == ['boot-challenge'] {
		println(new_boot_challenge()!)
		return
	}
	count := match args[0] {
		'review' { 7 }
		'check', 'select-media' { 8 }
		'stage' { 9 }
		'check-boot' { 10 }
	'check-installed', 'confirm-managed-trial-ssh' { 11 }
		'check-installed-ready' { 12 }
		'confirm-managed-trial' { 12 }
		'check-installed-health', 'observe-installed-health', 'observe-installed-health-ssh' { 14 }
		'stage-healthy-promotion', 'select-healthy-promotion' { 18 }
		else { return error(usage) }
	}
	if args.len != count { return error(usage) }
	approving := args[0] != 'review'
	if approving && !pkgcore.digest_valid(args[1]) {
		return error('invalid update review fingerprint')
	}
	values := args[if approving { 2 } else { 1 }..]
	request := Request{values[0], values[1], values[2], values[3], values[4], values[5]}
	if args[0] in ['stage', 'select-media', 'observe-installed-health', 'observe-installed-health-ssh', 'confirm-managed-trial', 'confirm-managed-trial-ssh', 'stage-healthy-promotion', 'select-healthy-promotion'] {
		os.signal_opt(.int, stop_update_stage)!
		os.signal_opt(.term, stop_update_stage)!
	}
	if args[0] == 'check-boot' {
		println(json2.encode(check_boot(request, args[1], values[6], values[7])!))
		return
	}
	if args[0] == 'check-installed' {
		println(json2.encode(check_installed(request, args[1], values[6], values[7], values[8])!))
		return
	}
	if args[0] == 'check-installed-ready' {
		println(json2.encode(check_installed_ready(request, args[1], values[6], values[7],
			values[8], values[9])!))
		return
	}
	if args[0] == 'check-installed-health' {
		println(json2.encode(check_installed_health(request, args[1], values[6], values[7],
			values[8], values[9], values[10], values[11])!))
		return
	}
	if args[0] == 'observe-installed-health' {
		println(json2.encode(observe_installed_health(request, args[1], values[6], values[7],
			values[8], values[9], values[10], values[11])!))
		return
	}
	if args[0] == 'confirm-managed-trial' {
		println(json2.encode(confirm_managed_trial(request, args[1], values[6], values[7],
			values[8], values[9])!))
		return
	}
	if args[0] == 'observe-installed-health-ssh' {
		println(json2.encode(observe_installed_health_ssh(request, args[1], values[6], values[7],
			values[8], values[9], values[10], values[11])!))
		return
	}
	if args[0] == 'confirm-managed-trial-ssh' {
		println(json2.encode(confirm_managed_trial_ssh(request, args[1], values[6], values[7], values[8])!))
		return
	}
	if args[0] == 'stage-healthy-promotion' {
		firmware := PromotionRequest{values[12], values[13], values[14], values[15]}
		println(json2.encode(stage_healthy_promotion(request, args[1], values[6], values[7],
			values[8], values[9], values[10], values[11], firmware)!))
		return
	}
	if args[0] == 'select-healthy-promotion' {
		firmware := PromotionSelectionRequest{values[12], values[13], values[14], values[15]}
		println(json2.encode(select_healthy_promotion(request, args[1], values[6], values[7],
			values[8], values[9], values[10], values[11], firmware)!))
		return
	}
	if args[0] == 'select-media' {
		println(json2.encode(select_media(request, args[1], update_stage_stopped)!))
		return
	}
	if args[0] == 'stage' {
		result := stage(request, args[1], values[6], update_stage_stopped)!
		println(json2.encode(result))
		return
	}
	result := review(request)!
	if approving { confirm_review(result, args[1])! }
	println(json2.encode(result))
}

fn main() {
	run(os.args[1..]) or {
		eprintln('vinix-system-update: ${err}')
		exit(1)
	}
}
