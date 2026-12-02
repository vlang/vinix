// SPDX-License-Identifier: GPL-2.0-or-later
module apkprovenance

import crypto.sha256
import os
import tarcore
import time

fn package_fixture(work string, architecture string) ! {
	info := 'pkgname = example\npkgver = 1-r0\narch = ${architecture}\norigin = example\ncommit = ${'a'.repeat(40)}\nlicense = MIT\n'
	mut concatenated := []u8{}
	for name, content in {
		'.PKGINFO':                           info
		'usr/bin/example':                    'original binary'
		'usr/share/example/examples':         'removed'
		'usr/share/licenses/example/LICENSE': 'sample license'
	} {
		mut part := tarcore.create_gzip(work + '/part.tar.gz')!
		part.add(tarcore.Member{ name: name, size: content.len }, content.bytes())!
		part.finish()!
		part.close_checked()!
		concatenated << os.read_bytes(work + '/part.tar.gz')!
	}
	os.write_file_array(work + '/example-1-r0.apk', concatenated)!
	os.write_file(work + '/packages', 'main\texample-1-r0.apk\n')!
}

fn test_archive_receipt_matches_unmodified_files_and_binds_source() ! {
	work := os.join_path(os.temp_dir(), 'vinix-apk-provenance-${os.getpid()}-${time.now().unix_micro()}')
	os.mkdir(work, mode: 0o700)!
	defer { os.rmdir_all(work) or {} }
	package_fixture(work, 'aarch64')!
	text := record('aarch64', 'https://example.invalid/alpine/v3.21/', work + '/packages', work)!
	assert text == record('aarch64', 'https://example.invalid/alpine/v3.21', work + '/packages', work)!
	files := {
		'/usr/bin/example':                    sha256.hexhash('overlaid binary')
		'/usr/share/licenses/example/LICENSE': sha256.hexhash('sample license')
	}
	matched := match_image(text, 'aarch64', files)!
	assert matched.mirror == 'https://example.invalid/alpine/v3.21'
	assert matched.receipt_sha256 == sha256.hexhash(text)
	assert matched.packages.len == 1
	assert matched.packages[0].package.archive_sha256 == hash_file(work + '/example-1-r0.apk')!
	assert matched.packages[0].package.aports_commit == 'a'.repeat(40)
	assert matched.packages[0].package.license == 'MIT'
	assert matched.packages[0].matching_files == ['/usr/share/licenses/example/LICENSE']
	assert !record('aarch64', 'https://user:password@example.invalid/path', work + '/packages', work)!.contains('password')
	for malformed in [text.replace('aarch64', 'x86_64'),
		text.replace('usr/bin/example', 'usr/../example'),
		text.replace('"format":1', '"format":1,"format":1'), text.trim_space()] {
		match_image(malformed, 'aarch64', files) or { continue }
		return error('accepted malformed provenance')
	}
}

fn test_package_selection_rejects_wrong_architecture_and_aliases() ! {
	work := os.join_path(os.temp_dir(), 'vinix-apk-selection-${os.getpid()}-${time.now().unix_micro()}')
	os.mkdir(work, mode: 0o700)!
	defer { os.rmdir_all(work) or {} }
	package_fixture(work, 'aarch64')!
	mut refused := false
	record('x86_64', 'https://example.invalid', work + '/packages', work) or { refused = true }
	assert refused
	os.write_file(work + '/packages', 'main\t../example-1-r0.apk\n')!
	refused = false
	record('aarch64', 'https://example.invalid', work + '/packages', work) or { refused = true }
	assert refused
}

fn test_architecture_prefixed_cache_keeps_the_canonical_package_archive() ! {
	work := os.join_path(os.temp_dir(), 'vinix-apk-prefixed-${os.getpid()}-${time.now().unix_micro()}')
	os.mkdir(work, mode: 0o700)!
	defer { os.rmdir_all(work) or {} }
	package_fixture(work, 'aarch64')!
	selection := work + '/packages'
	mirror := 'https://example.invalid/alpine/v3.21'
	canonical := record('aarch64', mirror, selection, work)!
	os.rename(work + '/example-1-r0.apk', work + '/aarch64_example-1-r0.apk')!
	with_prefix := record('aarch64', mirror, selection, work, arch_prefixed_cache: true)!
	assert with_prefix == canonical
}
