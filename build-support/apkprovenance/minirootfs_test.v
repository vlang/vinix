// SPDX-License-Identifier: GPL-2.0-or-later
module apkprovenance

import crypto.sha256
import os
import tarcore
import time

fn minirootfs_fixture(path string, database string, extra string) ! {
	mut archive := tarcore.create_gzip(path)!
	defer { archive.close() }
	for name, content in {
		'./lib/apk/db/installed': database
		'./bin/busybox':          'original command'
		'./etc/shadow':           'original account file'
	} {
		archive.add(tarcore.Member{ name: name, size: content.len }, content.bytes())!
	}
	archive.add(tarcore.Member{ name: './bin/sh', kind: `2`, linkname: '/bin/busybox' }, []u8{})!
	if extra != '' {
		archive.add(tarcore.Member{ name: extra, size: 4 }, 'data'.bytes())!
	}
	archive.finish()!
	archive.close_checked()!
}

fn installed_fixture() string {
	return 'P:ca-bundle\nV:1-r0\nA:noarch\nL:MPL-2.0 AND MIT\nF:etc/ssl\n\nP:busybox\nV:1-r0\nA:aarch64\nL:GPL-2.0-only\no:busybox\nc:${'a'.repeat(40)}\nF:bin\nR:busybox\n\n'
}

fn test_minirootfs_receipt_binds_exact_archive_and_matches_regular_bytes() ! {
	work := os.join_path(os.temp_dir(), 'vinix-minirootfs-${os.getpid()}-${time.now().unix_micro()}')
	os.mkdir(work, mode: 0o700)!
	defer { os.rmdir_all(work) or {} }
	path := work + '/alpine-minirootfs-3.21.7-aarch64.tar.gz'
	minirootfs_fixture(path, installed_fixture(), '')!
	digest := hash_file(path)!
	mirror := 'https://example.invalid/alpine/v3.21'
	text := record_minirootfs('aarch64', mirror, path, digest)!
	assert text == record_minirootfs('aarch64', mirror + '/', path, digest)!
	files := {
		'/bin/busybox': sha256.hexhash('original command')
		'/bin/sh':      sha256.hexhash('original command')
		'/etc/shadow':  sha256.hexhash('rewritten account file')
	}
	layer := match_minirootfs(text, 'aarch64', files)!
	assert layer.receipt_sha256 == sha256.hexhash(text)
	assert layer.archive_sha256 == digest
	assert layer.archive == os.file_name(path)
	assert layer.source_url == '${mirror}/releases/aarch64/${layer.archive}'
	assert layer.packages.map(it.name) == ['busybox', 'ca-bundle']
	assert layer.packages[0].aports_commit == 'a'.repeat(40)
	assert layer.packages[1].license == 'MPL-2.0 AND MIT'
	assert layer.matching_files == ['/bin/busybox']
	for private_mirror in ['https://login:opaque@example.invalid/alpine', '${mirror}?token=opaque'] {
		sanitized := record_minirootfs('aarch64', private_mirror, path, digest)!
		assert !sanitized.contains('opaque')
		assert match_minirootfs(sanitized, 'aarch64', files)!.source_url == ''
	}
	for malformed in [text.replace('"format":1', '"format":1,"format":1'),
		text.replace('/bin/busybox', '/bin/../busybox'), text.trim_space()] {
		match_minirootfs(malformed, 'aarch64', files) or { continue }
		return error('accepted a malformed minirootfs receipt')
	}
	mut refused := false
	match_minirootfs(text, 'x86_64', files) or { refused = true }
	assert refused
}

fn test_minirootfs_rejects_different_bytes_and_ambiguous_metadata() ! {
	work := os.join_path(os.temp_dir(), 'vinix-minirootfs-refusal-${os.getpid()}-${time.now().unix_micro()}')
	os.mkdir(work, mode: 0o700)!
	defer { os.rmdir_all(work) or {} }
	path := work + '/alpine-minirootfs-3.21.7-aarch64.tar.gz'
	database := installed_fixture()
	minirootfs_fixture(path, database, '')!
	pin := hash_file(path)!
	minirootfs_fixture(path, database.replace('GPL-2.0-only', 'Apache-2.0'), '')!
	mut refused := false
	record_minirootfs('aarch64', '', path, pin) or { refused = true }
	assert refused
	for invalid in [database.replace('A:aarch64', 'A:x86_64'),
		database.replace('L:GPL-2.0-only', 'L:GPL-2.0-only\nL:MIT'), database + database] {
		minirootfs_fixture(path, invalid, '')!
		record_minirootfs('aarch64', '', path, hash_file(path)!) or { continue }
		return error('accepted invalid package metadata from the minirootfs')
	}
	minirootfs_fixture(path, database, 'bin/busybox')!
	refused = false
	record_minirootfs('aarch64', '', path, hash_file(path)!) or { refused = true }
	assert refused
}
