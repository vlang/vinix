// SPDX-License-Identifier: GPL-2.0-or-later
module main

import os
import tools.packages.pkgcore
import tools.releasechecksums
import tools.releasesignature
import tools.sourcecommand

const signature_name = releasesignature.signature_name
const signature_namespace = releasesignature.signature_namespace

fn sign(repo string, tag string, commit string, checksums string, key string, destination string) ! {
	unsigned := pkgcore.read_metadata(checksums)!
	entries := releasechecksums.parse(unsigned, checksums)!
	if entries.len == 0 || signature_name in entries {
		return error('expected a non-empty unsigned release checksum list')
	}
	message := releasesignature.signing_message(repo, tag, commit, unsigned)!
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
	verified := releasesignature.verify_checksums(repo, tag, commit, checksums, signature, signers)!
	for asset in assets {
		digest := verified.digest(os.file_name(asset)) or { return error('asset is missing from the signed checksum list: ${asset}') }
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
