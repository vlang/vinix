// SPDX-License-Identifier: GPL-2.0-or-later
module main

import apkprovenance
import crypto.sha256
import json2
import os
import tarcore

fn provenance_archive(path string, receipt string, symlink bool) ! {
	mut archive := tarcore.create_gzip(path)!
	defer { archive.close() }
	file := 'network binary'
	archive.add(tarcore.Member{ name: 'usr/bin/example', size: file.len }, file.bytes())!
	if symlink {
		archive.add(tarcore.Member{ name: apkprovenance.network_receipt_path[1..], kind: `2`, linkname: 'elsewhere' }, []u8{})!
	} else if receipt != '' {
		archive.add(tarcore.Member{ name: apkprovenance.network_receipt_path[1..], size: receipt.len }, receipt.bytes())!
	}
	archive.finish()!
	archive.close_checked()!
}

fn test_image_receipt_matches_payload_and_preserves_legacy_manifest() ! {
	work := workspace()!
	defer { os.rmdir_all(work) or {} }
	path := work + '/initramfs.tar.gz'
	package := apkprovenance.Package{
		name:           'example'
		version:        '1-r0'
		architecture:   'x86_64'
		origin:         'example'
		aports_commit:  'a'.repeat(40)
		license:        'MIT'
		repository:     'main'
		archive:        'example-1-r0.apk'
		archive_sha256: 'b'.repeat(64)
	}
	payload := apkprovenance.PayloadFile{ path: '/usr/bin/example', sha256: sha256.hexhash('network binary') }
	receipt := '{"format":1,"architecture":"x86_64","packages":[{"info":${json2.encode(package)},' +
		'"files":[${json2.encode(payload)}]}]}\n'
	provenance_archive(path, receipt, false)!
	image := capture_archive(path, Artifact{}, 'x86_64', none)!
	layer := image.alpine_network or { return error('missing ISO Alpine provenance') }
	assert layer.receipt_sha256 == sha256.hexhash(receipt)
	assert layer.packages[0].matching_files == ['/usr/bin/example']
	mut refused := false
	capture_archive(path, Artifact{}, 'aarch64', none) or { refused = true }
	assert refused
	provenance_archive(path, '', false)!
	legacy := capture_archive(path, Artifact{}, 'x86_64', none)!
	assert !json2.encode(legacy).contains('alpine_network')
	provenance_archive(path, '', true)!
	refused = false
	capture_archive(path, Artifact{}, 'x86_64', none) or { refused = true }
	assert refused
}
