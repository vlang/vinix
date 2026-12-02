// SPDX-License-Identifier: GPL-2.0-or-later
module main

import crypto.sha256
import json2
import os
import tools.packages.pkgcore
import tools.releasesignature
import tools.sourcecommand

const update_test_tag = 'iso-2026-12-01-10'
const update_test_commit = '0123456789abcdef0123456789abcdef01234567'

fn run_fixture_tool(argv []string) ! {
	executable := os.find_abs_path_of_executable(argv[0])!
	result := sourcecommand.capture([executable, ...argv[1..]], os.environ(), 30, 4096, unsafe { nil })!
	if result.status != 0 { return error('${argv[0]} fixture failed: ${result.stderr}') }
}

fn fixture_sign(request Request, key string, assets []string) ! {
	mut unsigned := ''
	for name in assets {
		digest := pkgcore.hash_file(os.join_path(request.directory, name))!
		unsigned += '${digest}  ${name}\n'
	}
	fixture_seal(request, key, unsigned)!
}

fn fixture_seal(request Request, key string, unsigned string) ! {
	work := sourcecommand.temporary('vinix-update-sign')!
	defer { os.rmdir_all(work) or {} }
	message := os.join_path(work, 'message')
	os.write_file(message, releasesignature.signing_message(repository, request.expected_tag,
		request.commit, unsigned)!)!
	run_fixture_tool(['ssh-keygen', '-q', '-Y', 'sign', '-n', releasesignature.signature_namespace,
		'-f', key, message])!
	signature := os.read_file(message + '.sig')!
	os.write_file(os.join_path(request.directory, releasesignature.signature_name), signature)!
	os.write_file(os.join_path(request.directory, 'SHA256SUMS'),
		unsigned + '${sha256.hexhash(signature)}  ${releasesignature.signature_name}\n')!
}

fn fixture_asset(directory string, name string) !Asset {
	path := os.join_path(directory, name)
	return Asset{name, os.file_size(path), pkgcore.hash_file(path)!}
}

fn refused(request Request, reason string) ! {
	review(request) or {
		assert err.msg().contains(reason), err.msg()
		return
	}
	return error('review accepted an invalid candidate')
}

fn stage_refused(request Request, fingerprint string, destination string, cancel fn () bool, reason string) ! {
	stage(request, fingerprint, destination, cancel) or {
		assert err.msg().contains(reason), err.msg()
		return
	}
	return error('staging accepted an invalid candidate or destination')
}

fn staged_iso_started(parent string, image string) bool {
	names := os.ls(parent) or { panic(err) }
	for name in names {
		if name.starts_with(pending_prefix) && os.file_size(os.join_path(parent, name, image)) > 0 {
			return true
		}
	}
	return false
}

fn trial_media_refused(request Request, fingerprint string, cancel fn () bool, reason string) ! {
	select_media(request, fingerprint, cancel) or {
		assert err.msg().contains(reason), err.msg()
		return
	}
	return error('trial media accepted an invalid generation or selector')
}

fn exercise_trial_media(source Request, plan Review, inventory Inventory, key string, work string) ! {
	bank := os.join_path(work, 'trial-${source.architecture}')
	os.mkdir(bank, mode: 0o700)!
	old_generation := os.join_path(bank, media_generation_prefix + plan.fingerprint)
	assert stage(source, plan.fingerprint, old_generation, update_stage_stopped)! == plan
	request := Request{...source, directory: bank}
	boot := os.join_path(bank, media_name)
	old_image := os.join_path(old_generation, plan.candidate.image.name)

	os.write_file(boot, 'unrelated file')!
	trial_media_refused(request, plan.fingerprint, update_stage_stopped, 'is not a trial media link')!
	assert os.read_file(boot)! == 'unrelated file'
	os.rm(boot)!
	os.symlink('./' + media_generation_prefix + plan.fingerprint + '/' + plan.candidate.image.name, boot)!
	trial_media_refused(request, plan.fingerprint, update_stage_stopped, 'does not select a generation')!
	assert os.real_path(boot) == os.real_path(old_image)
	os.rm(boot)!

	first := select_media(request, plan.fingerprint, update_stage_stopped)!
	assert first.previous_target == '' && first.review == plan
	assert first.path == os.real_path(bank) + '/boot.iso'
	assert os.real_path(boot) == os.real_path(old_image)

	upgraded := os.join_path(work, 'trial-next-${source.architecture}')
	root := os.join_path(upgraded, 'root')
	os.mkdir_all(root)!
	new_tag := 'iso-2026-12-02'
	os.write_file(os.join_path(root, 'vinix-release'), new_tag + '\n')!
	iso := plan.candidate.image.name
	manifest := plan.candidate.inventory.name
	run_fixture_tool(['xorriso', '-as', 'mkisofs', '-quiet', '-o', os.join_path(upgraded, iso), root])!
	os.write_file(os.join_path(upgraded, manifest), json2.encode(Inventory{
		...inventory
		tag: new_tag
		image: Image{iso: fixture_asset(upgraded, iso)!, installed_release: new_tag}
	}) + '\n')!
	next_source := Request{...source, directory: upgraded, expected_tag: new_tag}
	fixture_sign(next_source, key, [iso, manifest])!
	next := review(next_source)!
	next_cache := os.join_path(bank, media_generation_prefix + next.fingerprint)
	assert stage(next_source, next.fingerprint, next_cache, update_stage_stopped)! == next
	next_request := Request{...next_source, directory: bank}
	next_image := os.join_path(next_cache, iso)

	cancel_after_preparation := fn [bank] () bool {
		names := os.ls(bank) or { panic(err) }
		return names.any(it.starts_with(media_temporary_prefix))
	}
	trial_media_refused(next_request, next.fingerprint, cancel_after_preparation, 'cancelled')!
	assert os.real_path(boot) == os.real_path(old_image)
	assert !os.ls(bank)!.any(it.starts_with(media_temporary_prefix))

	original := os.read_bytes(next_image)!
	mut damaged := original.clone()
	damaged[0] ^= 1
	os.write_file_array(next_image, damaged)!
	trial_media_refused(next_request, next.fingerprint, update_stage_stopped, 'match the signed image inventory')!
	assert os.real_path(boot) == os.real_path(old_image)
	os.write_file_array(next_image, original)!
	change_after_verification := fn [bank, next_image, damaged] () bool {
		names := os.ls(bank) or { panic(err) }
		if names.any(it.starts_with(media_temporary_prefix)) {
			os.write_file_array(next_image, damaged) or { panic(err) }
		}
		return false
	}
	trial_media_refused(next_request, next.fingerprint, change_after_verification, 'trial media changed')!
	assert os.real_path(boot) == os.real_path(old_image)
	assert !os.ls(bank)!.any(it.starts_with(media_temporary_prefix))
	os.write_file_array(next_image, original)!
	promoted := select_media(next_request, next.fingerprint, update_stage_stopped)!
	assert promoted.previous_target == first.target && promoted.review == next
	assert os.real_path(boot) == os.real_path(next_image)
	assert pkgcore.hash_file(os.real_path(boot))! == next.candidate.image.sha256

	rolled_back := select_media(request, plan.fingerprint, update_stage_stopped)!
	assert rolled_back.previous_target == promoted.target && rolled_back == MediaSelection{
		...first
		previous_target: promoted.target
	}
	assert os.real_path(boot) == os.real_path(old_image)
	assert pkgcore.hash_file(old_image)! == plan.candidate.image.sha256
	assert pkgcore.hash_file(next_image)! == next.candidate.image.sha256
}

fn exercise_update_cache(request Request, plan Review, work string, receipt ?Asset) ! {
	target := os.join_path(work, 'cache-${request.architecture}-${receipt != none}')
	staged := stage(request, plan.fingerprint, target, update_stage_stopped)!
	assert staged == plan
	assert os.stat(target)!.mode & 0o777 == 0o700
	mut assets := ['SHA256SUMS', releasesignature.signature_name, plan.candidate.image.name,
		plan.candidate.inventory.name]
	if package := receipt { assets << package.name }
	assert os.ls(target)!.sorted() == assets.sorted()
	for name in assets {
		destination := os.join_path(target, name)
		stat := os.lstat(destination)!
		assert stat.mode & 0o777 == 0o600
		assert stat.nlink == 1
		assert pkgcore.hash_file(destination)! == pkgcore.hash_file(os.join_path(request.directory, name))!
	}
	cache := Request{ ...request, directory: target }
	assert review(cache)! == plan
	stage_refused(request, plan.fingerprint, target, update_stage_stopped, 'already exists')!
	assert review(cache)! == plan
	os.write_file(os.join_path(target, releasesignature.signature_name), 'changed cache signature')!
	refused(cache, 'does not match the final checksum entry')!
	assert review(request)! == plan
}

fn exercise_update_cache_capacity(request Request, inventory Inventory, key string, work string) ! {
	directory := os.join_path(work, 'oversized-source')
	os.mkdir(directory, mode: 0o700)!
	// A sparse fixture tests the capacity gate without filling the filesystem.
	length := pkgcore.free_bytes(work)! + (u64(1) << 30)
	assert length < (u64(1) << 63)
	image := Asset{ ...inventory.image.iso, bytes: length }
	mut sparse := os.create(os.join_path(directory, image.name))!
	sparse.seek(i64(length) - 1, .start)!
	sparse.write([u8(0)])!
	sparse.close()
	manifest := 'vinix-image-amd64.json'
	os.write_file(os.join_path(directory, manifest), json2.encode(Inventory{
		...inventory
		image: Image{ ...inventory.image, iso: image }
	}) + '\n')!
	asset := fixture_asset(directory, manifest)!
	oversized := Request{ ...request, directory: directory }
	// The signed impossible length must be refused before copying or hashing it.
	fixture_seal(oversized, key, '${image.sha256}  ${image.name}\n${asset.sha256}  ${asset.name}\n')!
	approved := review_candidate_metadata(oversized)!
	target := os.join_path(work, 'oversized-cache')
	stage_refused(oversized, approved.fingerprint, target, update_stage_stopped, 'insufficient disk space')!
	assert !os.exists(target)
	assert !os.ls(work)!.any(it.starts_with(pending_prefix))
}

fn test_release_tags_use_real_dates_and_numeric_suffixes() ! {
	assert release_version('iso-2024-02-29')! == ReleaseVersion{'stable', '2024-02-29', 1}
	assert release_version('iso-preview-2026-12-01-10')! == ReleaseVersion{'preview', '2026-12-01', 10}
	for tag in ['iso-2026-02-29', 'iso-2026-13-01', 'iso-2026-12-00', 'iso-0000-01-01',
		'iso-2026-12-01-', 'iso-2026-12-01-02', 'iso-2026-12-01-1', 'iso-2026-12-01-4294967296',
		'iso-2026-1-01', 'iso-preview-2026-12-01-2x', 'nightly-2026-12-01', 'development'] {
		if _ := release_version(tag) { return error('accepted malformed release tag ${tag}') }
	}
}

fn test_real_ssh_signature_is_bound_to_the_target_and_complete_assets() ! {
	work := sourcecommand.temporary('vinix-system-update-test')!
	defer { os.rmdir_all(work) or {} }
	image_root := os.join_path(work, 'iso-root')
	os.mkdir(image_root, mode: 0o700)!
	os.write_file(os.join_path(image_root, 'vinix-release'), update_test_tag + '\n')!
	key := os.join_path(work, 'key')
	run_fixture_tool(['ssh-keygen', '-q', '-t', 'ed25519', '-N', '', '-f', key])!
	signers := os.join_path(work, 'allowed-signers')
	trust := '${repository} namespaces="${releasesignature.signature_namespace}" ${os.read_file(key + '.pub')!}'
	os.write_file(signers, trust)!
	for architecture in ['x86_64', 'aarch64'] {
		directory := os.join_path(work, architecture)
		os.mkdir(directory, mode: 0o700)!
		request := Request{directory, signers, architecture, 'iso-2026-12-01-2', update_test_tag, update_test_commit}
		suffix := target_suffix(architecture)!
		iso_name := 'vinix-${suffix}.iso'
		iso_path := os.join_path(directory, iso_name)
		run_fixture_tool(['xorriso', '-as', 'mkisofs', '-quiet', '-o', iso_path, image_root])!
		image := fixture_asset(directory, iso_name)!
		manifest_name := 'vinix-image-${suffix}.json'
		manifest_path := os.join_path(directory, manifest_name)
		receipt_name := 'vinix-packages-${suffix}.json'
		receipt_path := os.join_path(directory, receipt_name)
		receipt := pkgcore.IsoPackageReceipt{ architecture: architecture, iso_sha256: image.sha256 }
		inventory := Inventory{
			format:       1
			tag:          update_test_tag
			channel:      'stable'
			architecture: architecture
			source:       Source{repository, update_test_commit}
			image:        Image{ iso: image, installed_release: update_test_tag }
		}
		os.write_file(manifest_path, json2.encode(inventory) + '\n')!
		fixture_sign(request, key, [iso_name, manifest_name])!
		plan := review(request)!
		assert plan.candidate.image == image
		assert plan.candidate.package_receipt == none
		assert review(request)!.fingerprint == plan.fingerprint
		values := [directory, signers, architecture, request.installed_tag, update_test_tag,
			update_test_commit]
		run(['check', plan.fingerprint, ...values])!
		if _ := run(['check', '0'.repeat(64), ...values]) {
			return error('accepted the wrong approved fingerprint')
		}
		exercise_update_cache(request, plan, work, none)!
		exercise_trial_media(request, plan, inventory, key, work)!
		if architecture == 'x86_64' {
			exercise_update_cache_capacity(request, inventory, key, work)!
			target := os.join_path(work, 'new-cache')
			stage_refused(request, '0'.repeat(64), target, update_stage_stopped, 'fingerprint differs')!
			assert !os.exists(target)
			open_parent := os.join_path(work, 'shared')
			os.mkdir(open_parent)!
			os.chmod(open_parent, 0o777)!
			stage_refused(request, plan.fingerprint, os.join_path(open_parent, 'cache'),
				update_stage_stopped, 'protected from other writers')!
			os.symlink(os.join_path(work, 'missing'), target)!
			stage_refused(request, plan.fingerprint, target, update_stage_stopped, 'already exists')!
			assert os.is_link(target)
			os.rm(target)!
			cancel_during_copy := fn [work, iso_name] () bool {
				return staged_iso_started(work, iso_name)
			}
			stage_refused(request, plan.fingerprint, target, cancel_during_copy, 'cancelled')!
			assert !os.exists(target)
			assert !os.ls(work)!.any(it.starts_with(pending_prefix))
			competing_writer := fn [work, iso_name, target] () bool {
				if staged_iso_started(work, iso_name) && !os.exists(target) {
					os.mkdir(target) or { panic(err) }
				}
				return false
			}
			stage_refused(request, plan.fingerprint, target, competing_writer, 'cannot publish')!
			assert os.ls(target)!.len == 0
			assert !os.ls(work)!.any(it.starts_with(pending_prefix))
			os.rmdir(target)!
		}
		assert review(Request{ ...request, installed_tag: 'iso-2026-11-30' })!.fingerprint != plan.fingerprint
		os.write_file(signers, '# trust configuration changed\n' + trust)!
		assert review(request)!.fingerprint != plan.fingerprint
		trust_target := os.join_path(work, 'changed-trust-cache')
		stage_refused(request, plan.fingerprint, trust_target, update_stage_stopped, 'fingerprint differs')!
		assert !os.exists(trust_target)
		os.write_file(signers, trust)!
		refused(Request{ ...request, installed_tag: update_test_tag }, 'newer than')!
		refused(Request{ ...request, installed_tag: 'iso-2026-12-01-11' }, 'newer than')!
		refused(Request{ ...request, installed_tag: 'iso-preview-2026-11-30' }, 'different release channel')!
		refused(Request{ ...request, expected_tag: 'iso-2026-12-02' }, 'signature is invalid')!
		refused(Request{ ...request, commit: '0'.repeat(40) }, 'signature is invalid')!
		os.write_file(receipt_path, json2.encode(receipt) + '\n')!
		fixture_sign(request, key, [iso_name, manifest_name, receipt_name])!
		refused(request, 'inventory omits')!
		declared := fixture_asset(directory, receipt_name)!
		with_receipt := Inventory{ ...inventory, image: Image{ ...inventory.image, signed_package_receipt: declared } }
		os.write_file(manifest_path, json2.encode(with_receipt) + '\n')!
		fixture_sign(request, key, [iso_name, manifest_name, receipt_name])!
		receipt_plan := review(request)!
		checked_receipt := receipt_plan.candidate.package_receipt or { return error('missing reviewed receipt') }
		assert checked_receipt == declared
		exercise_update_cache(request, receipt_plan, work, declared)!
		os.write_file(receipt_path, 'modified package receipt')!
		refused(request, 'differs from the signed checksums')!
		wrong_receipt := pkgcore.IsoPackageReceipt{
			...receipt
			iso_sha256: '0'.repeat(64)
		}
		os.write_file(receipt_path, json2.encode(wrong_receipt) + '\n')!
		wrong_asset := fixture_asset(directory, receipt_name)!
		wrong_inventory := Inventory{
			...inventory
			image: Image{
				...inventory.image
				signed_package_receipt: wrong_asset
			}
		}
		os.write_file(manifest_path, json2.encode(wrong_inventory) + '\n')!
		fixture_sign(request, key, [iso_name, manifest_name, receipt_name])!
		refused(request, 'different image or architecture')!
		os.write_file(receipt_path, json2.encode(receipt) + '\n')!
		os.write_file(manifest_path, json2.encode(Inventory{ ...with_receipt, architecture: 'wrong' }) + '\n')!
		refused(request, 'differs from the signed checksums')!
		fixture_sign(request, key, [iso_name, manifest_name, receipt_name])!
		refused(request, 'target architecture')!
		os.write_file(manifest_path, json2.encode(with_receipt) + '\n')!
		fixture_sign(request, key, [iso_name, manifest_name, receipt_name])!
		os.mv(iso_path, iso_path + '.real')!
		os.symlink(iso_path + '.real', iso_path)!
		refused(request, 'ISO bytes or length')!
		os.rm(iso_path)!
		mut same_length := os.read_bytes(iso_path + '.real')!
		same_length[same_length.len - 1] ^= 1
		os.write_file_array(iso_path, same_length)!
		refused(request, 'ISO bytes or length')!
		target := os.join_path(work, 'tampered-cache')
		stage_refused(request, receipt_plan.fingerprint, target, update_stage_stopped, 'ISO bytes or length')!
		assert !os.exists(target)
		assert !os.ls(work)!.any(it.starts_with(pending_prefix))
	}
}
