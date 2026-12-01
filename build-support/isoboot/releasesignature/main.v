// SPDX-License-Identifier: GPL-2.0-or-later
module main

import crypto.sha256
import os
import tools.packages.pkgcore
import tools.releasechecksums
import tools.sourcecommand

const signature_name = 'SHA256SUMS.sig'
const signature_namespace = 'release@vinix-os.org'

fn signing_message(repo string, tag string, commit string, content string) !string {
	parts := repo.split('/')
	if parts.len != 2 || parts[0] == '' || !parts[0][0].is_alnum()
		|| parts[0].bytes().any(!it.is_alnum() && it !in [u8(`_`), `-`]!)
		|| parts[1] in ['', '.', '..']! || parts[1].bytes().any(!it.is_alnum() && it !in [
		u8(`_`),
		`-`,
		`.`,
	]!)
		|| tag.len == 0 || tag.bytes().any(it < 33 || it == 127)
		|| commit.len != 40 || commit.bytes().any(it !in '0123456789abcdef'.bytes()) {
		return error('expected a release repository, tag and full commit ID')
	}
	return 'Vinix release checksums v1\nrepository ${repo}\ntag ${tag}\ncommit ${commit}\n\n${content}'
}

fn sign(repo string, tag string, commit string, checksums string, key string, destination string) ! {
	unsigned := pkgcore.read_metadata(checksums)!
	entries := releasechecksums.parse(unsigned, checksums)!
	if entries.len == 0 || signature_name in entries {
		return error('expected a non-empty unsigned release checksum list')
	}
	message := signing_message(repo, tag, commit, unsigned)!
	work := sourcecommand.temporary('vinix-release-sign')!
	defer { os.rmdir_all(work) or {} }
	path := os.join_path(work, 'release')
	os.write_file(path, message)!
	executable := os.find_abs_path_of_executable('ssh-keygen')!
	mut child := os.new_process(executable)
	defer { child.close() }
	child.set_args(['-Y', 'sign', '-f', os.abs_path(key), '-n', signature_namespace, path])
	child.wait()
	if child.code != 0 || child.pid <= 0 {
		return error('could not sign the release checksum list')
	}
	armor := pkgcore.read_metadata(path + '.sig')!
	if armor.len == 0 || armor.len > 32 * 1024 { return error('invalid release signature length') }
	pkgcore.atomic_write_new(destination, armor)!
}

fn verify(repo string, tag string, commit string, checksums string, signature string, signers string, assets []string) ! {
	content := pkgcore.read_metadata(checksums)!
	entries := releasechecksums.parse(content, checksums)!
	armor := pkgcore.read_metadata(signature)!
	if armor.len == 0 || armor.len > 32 * 1024 { return error('invalid release signature length') }
	digest_line := '${sha256.hexhash(armor)}  ${signature_name}\n'
	if entries.len < 2 || !content.ends_with(digest_line) {
		return error('release signature does not match the final checksum entry')
	}
	unsigned := content[..content.len - digest_line.len]
	message := signing_message(repo, tag, commit, unsigned)!
	trusted := pkgcore.read_metadata(signers)!
	if trusted == '' { return error('trusted signer file is empty') }
	work := sourcecommand.temporary('vinix-release-verify')!
	defer { os.rmdir_all(work) or {} }
	path := os.join_path(work, 'release')
	proof := os.join_path(work, 'release.sig')
	trust := os.join_path(work, 'signers')
	os.write_file(path, message)!
	os.write_file(proof, armor)!
	os.write_file(trust, trusted)!
	mut input := os.open(path)!
	defer { input.close() }
	executable := os.find_abs_path_of_executable('ssh-keygen')!
	result := sourcecommand.capture_input([executable, '-Y', 'verify', '-f', trust, '-I', repo,
		'-n', signature_namespace, '-s', proof], os.environ(), input.fd, 30, 8192)!
	if result.status != 0 {
		return error('release signature is invalid for the expected identity and trusted signers')
	}
	for asset in assets {
		digest := entries[os.file_name(asset)] or { return error('asset is missing from the signed checksum list: ${asset}') }
		if pkgcore.hash_file(asset)! != digest {
			return error('asset differs from the signed checksum: ${asset}')
		}
		println('${asset}: OK')
	}
	println('Verified release checksum signature for ${repo} ${tag} at ${commit}')
}

fn run() ! {
	args := os.args[1..]
	if args.len < 7 || (args[0] == 'sign' && args.len != 7) {
		return error('Usage\n  release-signature sign REPO TAG COMMIT SHA256SUMS KEY OUTPUT\n  release-signature verify REPO TAG COMMIT SHA256SUMS SIGNATURE ALLOWED_SIGNERS [ASSET ...]')
	}
	match args[0] {
		'sign' { sign(args[1], args[2], args[3], args[4], args[5], args[6])! }
		'verify' { verify(args[1], args[2], args[3], args[4], args[5], args[6], args[7..])! }
		else { return error('expected sign or verify') }
	}
}

fn main() {
	run() or {
		eprintln('release-signature: ${err}')
		exit(1)
	}
}
