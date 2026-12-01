// SPDX-License-Identifier: GPL-2.0-or-later
module main

import crypto.sha256
import json2
import os
import tarcore
import tools.packages.pkgcore
import tools.releasesignature
import tools.sourcecommand

const test_tag = 'iso-preview-2026-12-01-3'
const previous_tag = 'iso-preview-2026-12-01-2'
const repository = 'vlang/vinix'

struct Plan {
	format      int
	fingerprint string
}

fn command(argv []string) !sourcecommand.Output {
	executable := os.find_abs_path_of_executable(argv[0])!
	result := sourcecommand.capture([executable, ...argv[1..]], os.environ(), 60,
		pkgcore.max_metadata, unsafe { nil })!
	if result.status != 0 { return error('${argv[0]} failed: ${result.stderr}') }
	return result
}

fn make_iso(state string, iso string, arch string) ! {
	root := os.join_path(state, 'iso-root-${arch}')
	boot := os.join_path(root, 'boot')
	os.mkdir_all(boot)!
	mut archive := tarcore.create_gzip(os.join_path(boot, 'initramfs.tar.gz'))!
	defer { archive.close() }
	for name, content in {
		'etc/vinix-release':    test_tag + '\n'
		'fixture-architecture': arch + '\n'
	} {
		data := content.bytes()
		archive.add(tarcore.Member{ name: name, size: data.len }, data)!
	}
	archive.finish()!
	archive.close_checked()!
	command(['xorriso', '-as', 'mkisofs', '-quiet', '-o', iso, root])!
}

fn qualify(manifest_tool string, signer_tool string, review_tool string, state string) ! {
	os.mkdir(state, mode: 0o700)!
	bundle := os.join_path(state, 'bundle')
	os.mkdir(bundle, mode: 0o700)!
	root := command(['git', 'rev-parse', '--show-toplevel'])!.stdout.trim_space()
	commit := command(['git', '-C', root, 'rev-parse', 'HEAD'])!.stdout.trim_space()
	compiler := os.find_abs_path_of_executable('v')!
	mut assets := []string{}
	for architecture, suffix in {
		'x86_64':  'amd64'
		'aarch64': 'arm64'
	} {
		iso := os.join_path(bundle, 'vinix-${suffix}.iso')
		manifest := os.join_path(bundle, 'vinix-image-${suffix}.json')
		make_iso(state, iso, architecture)!
		captured := command([manifest_tool, 'record', iso, architecture, test_tag, 'preview',
			repository, root, commit, os.join_path(state, 'no-ui2'), compiler])!
		os.write_file(manifest, captured.stdout)!
		verified := command([manifest_tool, 'verify', iso, manifest])!
		os.write_file(os.join_path(state, 'inventory-${suffix}.log'), verified.stdout)!
		assets << [iso, manifest]
	}
	mut checksums := ''
	for asset in assets {
		checksums += '${pkgcore.hash_file(asset)!}  ${os.file_name(asset)}\n'
	}
	sums := os.join_path(bundle, 'SHA256SUMS')
	proof := os.join_path(bundle, releasesignature.signature_name)
	trust := os.join_path(state, 'allowed-signers')
	work := sourcecommand.temporary('vinix-system-update-fixture-key')!
	defer { os.rmdir_all(work) or {} }
	key := os.join_path(work, 'key')
	command(['ssh-keygen', '-q', '-N', '', '-t', 'ed25519', '-f', key])!
	os.write_file(trust, '${repository} namespaces="${releasesignature.signature_namespace}" ${os.read_file(key + '.pub')!}')!
	os.write_file(sums, checksums)!
	command([signer_tool, 'sign', repository, test_tag, commit, sums, key, proof])!
	os.rm(key)!
	checksums += '${sha256.hexhash(os.read_file(proof)!)}  ${releasesignature.signature_name}\n'
	os.write_file(sums, checksums)!
	verified := command([signer_tool, 'verify', repository, test_tag, commit, sums, proof, trust,
		...assets])!
	os.write_file(os.join_path(state, 'release-signature.log'), verified.stdout)!
	mut reviews := map[string]string{}
	for architecture in ['x86_64', 'aarch64'] {
		arguments := [bundle, trust, architecture, previous_tag, test_tag, commit]
		plan := command([review_tool, 'review', ...arguments])!.stdout
		parsed := json2.decode[Plan](plan)!
		if parsed.format != 1 || !pkgcore.digest_valid(parsed.fingerprint) {
			return error('invalid update review output')
		}
		checked := command([review_tool, 'check', parsed.fingerprint, ...arguments])!.stdout
		if checked != plan { return error('candidate review changed before approval') }
		os.write_file(os.join_path(state, 'review-${architecture}.json'), plan)!
		cache := os.join_path(state, 'cache-${architecture}')
		staged := command([review_tool, 'stage', parsed.fingerprint, ...arguments, cache])!.stdout
		if staged != plan { return error('staging returned a different review') }
		os.write_file(os.join_path(state, 'stage-${architecture}.json'), staged)!
		reviews[architecture] = plan
	}
	os.mv(bundle, os.join_path(state, 'original-bundle'))!
	for architecture in ['x86_64', 'aarch64'] {
		cache := os.join_path(state, 'cache-${architecture}')
		plan := reviews[architecture]
		fingerprint := json2.decode[Plan](plan)!.fingerprint
		checked := command([review_tool, 'check', fingerprint, cache, trust, architecture,
			previous_tag, test_tag, commit])!.stdout
		if checked != plan { return error('independent cache validation returned a different review') }
		os.write_file(os.join_path(state, 'cache-check-${architecture}.json'), checked)!
		println('${architecture} signed system upgrade review and independent cache check PASS')
	}
}

fn main() {
	if os.args.len != 5 {
		eprintln('usage: system-update-review IMAGE_MANIFEST RELEASE_SIGNATURE SYSTEM_UPDATE NEW_STATE_DIR')
		exit(2)
	}
	qualify(os.args[1], os.args[2], os.args[3], os.args[4]) or {
		eprintln(err)
		exit(1)
	}
}
