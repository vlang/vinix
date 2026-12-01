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
		assert review(Request{ ...request, installed_tag: 'iso-2026-11-30' })!.fingerprint != plan.fingerprint
		os.write_file(signers, '# trust configuration changed\n' + trust)!
		assert review(request)!.fingerprint != plan.fingerprint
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
		checked_receipt := review(request)!.candidate.package_receipt or { return error('missing reviewed receipt') }
		assert checked_receipt == declared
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
	}
}
