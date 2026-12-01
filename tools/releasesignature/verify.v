// SPDX-License-Identifier: GPL-2.0-or-later
module releasesignature

import crypto.sha256
import os
import tools.packages.pkgcore
import tools.releasechecksums
import tools.sourcecommand

pub const signature_name = 'SHA256SUMS.sig'
pub const signature_namespace = 'release@vinix-os.org'

pub struct VerifiedChecksums {
	entries map[string]string
pub:
	checksums_sha256 string
	signers_sha256   string
}

pub fn (verified VerifiedChecksums) digest(name string) ?string {
	return verified.entries[name] or { return none }
}

pub fn signing_message(repo string, tag string, commit string, content string) !string {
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

// Return the authenticated checksums from the exact bytes sent to ssh-keygen.
// Callers can check assets against this table without reopening SHA256SUMS.
pub fn verify_checksums(repo string, tag string, commit string, checksums string, signature string, signers string) !VerifiedChecksums {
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
	return VerifiedChecksums{
		entries:          entries
		checksums_sha256: sha256.hexhash(content)
		signers_sha256:   sha256.hexhash(trusted)
	}
}
