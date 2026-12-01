// SPDX-License-Identifier: GPL-2.0-or-later
module main

import crypto.sha256
import os
import tools.sourcecommand

const fixture_commit = '0123456789abcdef0123456789abcdef01234567'
const fixture_repo = 'local/vinix'
const fixture_tag = 'iso-preview-2026-12-01'

fn fixture_key(work string, name string) !string {
	path := os.join_path(work, name)
	executable := os.find_abs_path_of_executable('ssh-keygen')!
	mut child := os.new_process(executable)
	defer { child.close() }
	child.set_args(['-q', '-t', 'ed25519', '-N', '', '-f', path])
	child.wait()
	if child.code != 0 || child.pid <= 0 { return error('could not generate fixture signing key') }
	return path
}

fn test_release_signature() ! {
	work := sourcecommand.temporary('vinix-release-signature-test')!
	defer { os.rmdir_all(work) or {} }
	key := fixture_key(work, 'key')!
	other_key := fixture_key(work, 'other-key')!
	checksums := os.join_path(work, 'SHA256SUMS')
	proof := os.join_path(work, signature_name)
	trust := os.join_path(work, 'trusted-signers')
	first := sha256.hexhash('image') + '  vinix-amd64.iso\n'
	second := sha256.hexhash('inventory') + '  vinix-image-amd64.json\n'
	unsigned := first + second
	public_key := os.read_file(key + '.pub')!
	os.write_file(trust, '${fixture_repo} namespaces="${signature_namespace}" ${public_key}')!
	os.write_file(checksums, unsigned)!
	sign(fixture_repo, fixture_tag, fixture_commit, checksums, key, proof)!
	armor := os.read_file(proof)!
	digest := sha256.hexhash(armor) + '  ' + signature_name + '\n'
	os.write_file(checksums, unsigned + digest)!
	image := os.join_path(work, 'vinix-amd64.iso')
	os.write_file(image, 'image')!
	verify(fixture_repo, fixture_tag, fixture_commit, checksums, proof, trust, [image])!
	os.write_file(image, 'changed image')!
	if _ := verify(fixture_repo, fixture_tag, fixture_commit, checksums, proof, trust, [image]) {
		assert false, 'accepted an asset with a changed digest'
	}
	if _ := verify(fixture_repo, fixture_tag, fixture_commit, checksums, proof, trust, [key]) {
		assert false, 'accepted an asset outside the signed checksum list'
	}
	for identity in [[fixture_repo, 'iso-preview-other', fixture_commit],
		[fixture_repo, fixture_tag, '1123456789abcdef0123456789abcdef01234567'],
		['other/vinix', fixture_tag, fixture_commit]] {
		if _ := verify(identity[0], identity[1], identity[2], checksums, proof, trust, []) {
			assert false, 'accepted wrong release identity ${identity}'
		}
	}
	for manifest in [unsigned, second + first + digest, unsigned + digest + digest,
		first.replace('vinix-amd64.iso', '../vinix-amd64.iso') + second + digest,
		sha256.hexhash('other') + '  vinix-amd64.iso\n' + second + digest] {
		os.write_file(checksums, manifest)!
		if _ := verify(fixture_repo, fixture_tag, fixture_commit, checksums, proof, trust, []) {
			assert false, 'accepted changed checksum list'
		}
	}
	os.write_file(checksums, unsigned + digest)!
	os.write_file(trust, fixture_repo + ' ' + os.read_file(other_key + '.pub')!)!
	if _ := verify(fixture_repo, fixture_tag, fixture_commit, checksums, proof, trust, []) {
		assert false, 'accepted a key outside the allowed-signers file'
	}
	os.write_file(trust, '${fixture_repo} namespaces="${signature_namespace}" ${public_key}')!
	bad_armor := armor.replace('BEGIN SSH SIGNATURE', 'BEGIN OTHER SIGNATURE')
	os.write_file(proof, bad_armor)!
	os.write_file(checksums, unsigned + sha256.hexhash(bad_armor) + '  ' + signature_name + '\n')!
	if _ := verify(fixture_repo, fixture_tag, fixture_commit, checksums, proof, trust, []) {
		assert false, 'accepted a replaced signature with an updated checksum'
	}
	os.write_file(checksums, unsigned)!
	if _ := sign(fixture_repo, fixture_tag, fixture_commit, checksums, key, proof) {
		assert false, 'replaced an existing signature output'
	}
	assert os.read_file(proof)! == bad_armor
}
