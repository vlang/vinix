// SPDX-License-Identifier: GPL-2.0-or-later
module main

import crypto.sha256
import hwhost
import json2
import os
import tools.packages.pkgcore
import tools.releasesignature
import tools.sourcecommand

const project = 'vlang/vinix'
const base_tag = 'iso-preview-2026-11-28'
const old_tag = 'iso-preview-2026-12-01'
const next_tag = 'iso-preview-2026-12-02'
const generation_prefix = 'generation-'

struct ReviewPlan {
	fingerprint string
}

struct Generation {
	tag         string
	fingerprint string
	image       string
	digest      string
}

fn invoke(argv []string, timeout f64) !sourcecommand.Output {
	exe := os.find_abs_path_of_executable(argv[0])!
	return sourcecommand.capture([exe, ...argv[1..]], os.environ(), timeout,
		pkgcore.max_metadata, unsafe { nil })
}

fn checked(argv []string, timeout f64) !sourcecommand.Output {
	output := invoke(argv, timeout)!
	if output.status != 0 { return error('${argv[0]} failed: ${output.stderr}') }
	return output
}

fn stage_generation(host hwhost.Host, state string, bank string, guest string, kernel string,
	tool string, manifest_tool string, signer_tool string, signers string, key string, commit string,
	checkout string, tag string) !Generation {
	assembly := os.join_path(state, tag)
	extras := os.join_path(assembly, 'extras')
	os.mkdir_all(os.join_path(extras, 'etc'))!
	os.write_file(os.join_path(extras, 'etc', 'vinix-release'), tag + '\n')!
	initramfs := hwhost.build_initramfs(guest, 'update-media', assembly, extras)!
	args := hwhost.boot_media(host, kernel, initramfs, '', assembly)!
	bundle := os.join_path(assembly, 'bundle')
	os.mkdir(bundle, mode: 0o700)!
	image := os.join_path(bundle, 'vinix-amd64.iso')
	os.rename(args.last(), image)!
	manifest := os.join_path(bundle, 'vinix-image-amd64.json')
	inventory := checked([manifest_tool, 'record', image, host.arch, tag, 'preview', project,
		checkout, commit, os.join_path(state, 'no-ui2'), host.v], 120)!
	os.write_file(manifest, inventory.stdout)!
	checksums := os.join_path(bundle, 'SHA256SUMS')
	signature := os.join_path(bundle, releasesignature.signature_name)
	digest := pkgcore.hash_file(image)!
	text := '${digest}  vinix-amd64.iso\n${pkgcore.hash_file(manifest)!}  vinix-image-amd64.json\n'
	os.write_file(checksums, text)!
	checked([signer_tool, 'sign', project, tag, commit, checksums, key, signature], 60)!
	os.write_file(checksums, text + '${sha256.hexhash(os.read_file(signature)!)}  ${releasesignature.signature_name}\n')!
	arguments := [bundle, signers, host.arch, base_tag, tag, commit]
	review := checked([tool, 'review', ...arguments], 120)!.stdout
	parsed := json2.decode[ReviewPlan](review)!
	if !pkgcore.digest_valid(parsed.fingerprint) {
		return error('invalid media review fingerprint')
	}
	os.write_file(os.join_path(assembly, 'review.json'), review)!
	cache := os.join_path(bank, generation_prefix + parsed.fingerprint)
	staged := checked([tool, 'stage', parsed.fingerprint, ...arguments, cache], 120)!.stdout
	if staged != review { return error('staged media review differs') }
	os.rename(bundle, os.join_path(assembly, 'offline-original'))!
	return Generation{tag, parsed.fingerprint, os.join_path(cache, 'vinix-amd64.iso'), digest}
}

fn select_generation(tool string, state string, name string, bank string, signers string,
	commit string, generation Generation) ! {
	result := checked([tool, 'select-media', generation.fingerprint, bank, signers, 'x86_64', base_tag,
		generation.tag, commit], 120)!
	os.write_file(os.join_path(state, 'selection-${name}.json'), result.stdout)!
	boot := os.join_path(bank, 'boot.iso')
	if os.real_path(boot) != os.real_path(generation.image)
		|| pkgcore.hash_file(os.real_path(boot))! != generation.digest {
		return error('selected media differs from the reviewed generation')
	}
}

fn boot_selection(host hwhost.Host, state string, name string, bank string, tag string) ! {
	argv := [host.qemu, '-machine', 'q35,smm=off', ...host.accelerator(), '-m', '1024', '-drive',
		'if=pflash,format=raw,unit=0,readonly=on,file=' + host.firmware, '-cdrom',
		os.join_path(bank, 'boot.iso'), '-boot', 'order=d', '-display', 'none', '-serial', 'stdio',
		'-monitor', 'none', '-nic', 'none']
	os.write_file(os.join_path(state, 'qemu-${name}.argv.json'), json2.encode(argv) + '\n')!
	log := invoke(argv, 120)!
	os.write_file(os.join_path(state, 'serial-${name}.log'), log.stdout + log.stderr)!
	if log.status != 0 || !log.stdout.split_into_lines().contains('TRIAL MEDIA release=${tag}') {
		return error('trial media did not boot the selected release. See serial-${name}.log')
	}
	println('TRIAL MEDIA ${name} ${tag} PASS')
}

fn qualify(tool string, manifest_tool string, signer_tool string, kernel string, state string) ! {
	os.mkdir(state, mode: 0o700)!
	root := hwhost.find_root(@FILE)!
	host := hwhost.find_host(root, 'x86_64', '')!
	key_work := sourcecommand.temporary('vinix-trial-sign')!
	defer { os.rmdir_all(key_work) or {} }
	// A separate checkout pins release provenance across both assemblies
	// while other sessions can continue committing to the original checkout.
	checkout := os.join_path(key_work, 'checkout')
	checked(['git', 'clone', '--quiet', '--shared', '--no-checkout', root, checkout], 30)!
	commit := checked(['git', '-C', checkout, 'rev-parse', 'HEAD'], 15)!.stdout.trim_space()
	os.write_file(os.join_path(state, 'source.txt'), commit + '\n')!
	os.write_file(os.join_path(state, 'kernel.sha256'), pkgcore.hash_file(kernel)! + '\n')!
	guest := hwhost.build_program(host, os.join_path(root, 'tests', 'system-update-media',
		'guest'), os.join_path(state, 'guest'), 'init', [])!
	key := os.join_path(key_work, 'test-release-key')
	checked(['ssh-keygen', '-q', '-N', '', '-t', 'ed25519', '-f', key], 30)!
	signers := os.join_path(state, 'allowed-signers')
	os.write_file(signers, '${project} namespaces="${releasesignature.signature_namespace}" ${os.read_file(key + '.pub')!}')!
	bank := os.join_path(state, 'media')
	os.mkdir(bank, mode: 0o700)!
	old := stage_generation(host, state, bank, guest, kernel, tool, manifest_tool, signer_tool,
		signers, key, commit, checkout, old_tag)!
	next := stage_generation(host, state, bank, guest, kernel, tool, manifest_tool, signer_tool,
		signers, key, commit, checkout, next_tag)!
	select_generation(tool, state, 'original', bank, signers, commit, old)!
	boot_selection(host, state, 'original', bank, old.tag)!
	select_generation(tool, state, 'candidate', bank, signers, commit, next)!
	boot_selection(host, state, 'candidate', bank, next.tag)!
	select_generation(tool, state, 'restored', bank, signers, commit, old)!
	boot_selection(host, state, 'restored', bank, old.tag)!
	if pkgcore.hash_file(old.image)! != old.digest || pkgcore.hash_file(next.image)! != next.digest {
		return error('a retained trial image changed after selection and rollback')
	}
}

fn main() {
	if os.args.len != 6 {
		eprintln('usage: system-update-media SYSTEM_UPDATE IMAGE_MANIFEST RELEASE_SIGNATURE KERNEL NEW_STATE_DIR')
		exit(2)
	}
	qualify(os.args[1], os.args[2], os.args[3], os.args[4], os.args[5]) or {
		eprintln(err)
		exit(1)
	}
}
