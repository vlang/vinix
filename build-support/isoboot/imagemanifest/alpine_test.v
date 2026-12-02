// SPDX-License-Identifier: GPL-2.0-or-later
module main

import apkprovenance
import crypto.sha256
import json2
import os
import tarcore

fn provenance_archive(path string, receipts map[string]string, symlink string) ! {
	mut archive := tarcore.create_gzip(path)!
	defer { archive.close() }
	file := 'network binary'
	archive.add(tarcore.Member{ name: 'usr/bin/example', size: file.len }, file.bytes())!
	for receipt_path, receipt in receipts {
		archive.add(tarcore.Member{ name: receipt_path[1..], size: receipt.len }, receipt.bytes())!
	}
	if symlink != '' {
		archive.add(tarcore.Member{ name: symlink[1..], kind: `2`, linkname: 'elsewhere' }, []u8{})!
	}
	archive.finish()!
	archive.close_checked()!
}

fn provenance_receipt(payload_sha256 string) string {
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
	payload := apkprovenance.PayloadFile{ path: '/usr/bin/example', sha256: payload_sha256 }
	return '{"format":1,"architecture":"x86_64","packages":[{"info":${json2.encode(package)},' +
		'"files":[${json2.encode(payload)}]}]}\n'
}

fn test_image_receipts_match_payload_independently() ! {
	work := workspace()!
	defer { os.rmdir_all(work) or {} }
	path := work + '/initramfs.tar.gz'
	matching := provenance_receipt(sha256.hexhash('network binary'))
	overwritten := provenance_receipt(sha256.hexhash('previous package content'))
	provenance_archive(path, {
		apkprovenance.network_receipt_path:        matching
		apkprovenance.toolchain_receipt_path:      overwritten
		apkprovenance.developer_tools_receipt_path: matching
		apkprovenance.utilities_receipt_path:      matching
		apkprovenance.x11_receipt_path:            matching
		apkprovenance.x11_legacy_glx_receipt_path: overwritten
		apkprovenance.ruby_receipt_path:           matching
		apkprovenance.go_receipt_path:             overwritten
		apkprovenance.java_receipt_path:           matching
		apkprovenance.firefox_receipt_path:        overwritten
		apkprovenance.python_receipt_path:         matching
		apkprovenance.libreoffice_receipt_path:     overwritten
		apkprovenance.qemu_system_receipt_path:     matching
		apkprovenance.qemu_user_receipt_path:       overwritten
		apkprovenance.tcc_receipt_path:             overwritten
		apkprovenance.hyprland_receipt_path:        matching
		apkprovenance.docker_receipt_path:          overwritten
	}, '')!
	image := capture_archive(path, Artifact{}, 'x86_64', none)!
	network := image.alpine_network or { return error('missing Alpine network provenance') }
	toolchain := image.alpine_toolchain or { return error('missing Alpine toolchain provenance') }
	developer_tools := image.alpine_developer_tools or {
		return error('missing Alpine developer tools provenance')
	}
	utilities := image.alpine_utilities or { return error('missing Alpine utilities provenance') }
	x11 := image.alpine_x11 or { return error('missing Alpine X11 provenance') }
	legacy_glx := image.alpine_x11_legacy_glx or { return error('missing Alpine legacy GLX provenance') }
	ruby := image.alpine_ruby or { return error('missing Alpine Ruby provenance') }
	go_layer := image.alpine_go or { return error('missing Alpine Go provenance') }
	java := image.alpine_java or { return error('missing Alpine OpenJDK provenance') }
	firefox := image.alpine_firefox or { return error('missing Alpine Firefox provenance') }
	python := image.alpine_python or { return error('missing Alpine Python provenance') }
	libreoffice := image.alpine_libreoffice or { return error('missing Alpine LibreOffice provenance') }
	qemu_system := image.alpine_qemu_system or { return error('missing Alpine QEMU system provenance') }
	qemu_user := image.alpine_qemu_user or { return error('missing Alpine QEMU user provenance') }
	tcc := image.alpine_tcc or { return error('missing Alpine TCC provenance') }
	hyprland := image.alpine_hyprland or { return error('missing Alpine Hyprland provenance') }
	docker := image.alpine_docker or { return error('missing Alpine Docker provenance') }
	assert network.receipt_sha256 == sha256.hexhash(matching)
	assert network.packages[0].matching_files == ['/usr/bin/example']
	assert toolchain.receipt_sha256 == sha256.hexhash(overwritten)
	assert toolchain.packages[0].matching_files.len == 0
	assert developer_tools.receipt_sha256 == sha256.hexhash(matching)
	assert developer_tools.packages[0].matching_files == ['/usr/bin/example']
	assert utilities.packages[0].matching_files == ['/usr/bin/example']
	assert x11.receipt_sha256 == sha256.hexhash(matching)
	assert x11.packages[0].matching_files == ['/usr/bin/example']
	assert legacy_glx.receipt_sha256 == sha256.hexhash(overwritten)
	assert legacy_glx.packages[0].matching_files.len == 0
	assert ruby.receipt_sha256 == sha256.hexhash(matching)
	assert ruby.packages[0].matching_files == ['/usr/bin/example']
	assert go_layer.receipt_sha256 == sha256.hexhash(overwritten)
	assert go_layer.packages[0].matching_files.len == 0
	assert java.receipt_sha256 == sha256.hexhash(matching)
	assert java.packages[0].matching_files == ['/usr/bin/example']
	assert firefox.receipt_sha256 == sha256.hexhash(overwritten)
	assert firefox.packages[0].matching_files.len == 0
	assert python.receipt_sha256 == sha256.hexhash(matching)
	assert python.packages[0].matching_files == ['/usr/bin/example']
	assert libreoffice.receipt_sha256 == sha256.hexhash(overwritten)
	assert libreoffice.packages[0].matching_files.len == 0
	assert qemu_system.receipt_sha256 == sha256.hexhash(matching)
	assert qemu_system.packages[0].matching_files == ['/usr/bin/example']
	assert qemu_user.receipt_sha256 == sha256.hexhash(overwritten)
	assert qemu_user.packages[0].matching_files.len == 0
	assert tcc.receipt_sha256 == sha256.hexhash(overwritten)
	assert tcc.packages[0].matching_files.len == 0
	assert hyprland.receipt_sha256 == sha256.hexhash(matching)
	assert hyprland.packages[0].matching_files == ['/usr/bin/example']
	assert docker.receipt_sha256 == sha256.hexhash(overwritten)
	assert docker.packages[0].matching_files.len == 0
}

fn test_image_rejects_invalid_alpine_receipts() ! {
	work := workspace()!
	defer { os.rmdir_all(work) or {} }
	path := work + '/initramfs.tar.gz'
	provenance_archive(path, {
		apkprovenance.utilities_receipt_path: provenance_receipt(sha256.hexhash('network binary'))
	}, '')!
	mut refused := false
	capture_archive(path, Artifact{}, 'aarch64', none) or { refused = true }
	assert refused
	for receipt_path in alpine_receipt_paths {
		provenance_archive(path, map[string]string{}, receipt_path)!
		refused = false
		capture_archive(path, Artifact{}, 'x86_64', none) or { refused = true }
		assert refused
	}
}

fn test_image_preserves_legacy_manifests() ! {
	work := workspace()!
	defer { os.rmdir_all(work) or {} }
	path := work + '/initramfs.tar.gz'
	provenance_archive(path, map[string]string{}, '')!
	legacy := capture_archive(path, Artifact{}, 'x86_64', none)!
	legacy_text := json2.encode(legacy)
	assert !legacy_text.contains('alpine_network')
	assert !legacy_text.contains('alpine_toolchain')
	assert !legacy_text.contains('alpine_developer_tools')
	assert !legacy_text.contains('alpine_utilities')
	assert !legacy_text.contains('alpine_minirootfs')
	assert !legacy_text.contains('alpine_x11')
	assert !legacy_text.contains('alpine_ruby')
	assert !legacy_text.contains('alpine_go')
	assert !legacy_text.contains('alpine_java')
	assert !legacy_text.contains('alpine_firefox')
	assert !legacy_text.contains('alpine_python')
	assert !legacy_text.contains('alpine_libreoffice')
	assert !legacy_text.contains('alpine_qemu_system')
	assert !legacy_text.contains('alpine_qemu_user')
	assert !legacy_text.contains('alpine_tcc')
	assert !legacy_text.contains('alpine_hyprland')
	assert !legacy_text.contains('alpine_docker')
	provenance_archive(path, {
		apkprovenance.network_receipt_path: provenance_receipt(sha256.hexhash('network binary'))
	}, '')!
	network := capture_archive(path, Artifact{}, 'x86_64', none)!
	network_text := json2.encode(network)
	assert network_text.contains('alpine_network')
	assert !network_text.contains('alpine_toolchain')
	assert !network_text.contains('alpine_developer_tools')
	assert !network_text.contains('alpine_utilities')
	assert !network_text.contains('alpine_minirootfs')
	assert !network_text.contains('alpine_x11')
	assert !network_text.contains('alpine_ruby')
	assert !network_text.contains('alpine_go')
	assert !network_text.contains('alpine_java')
	assert !network_text.contains('alpine_firefox')
	assert !network_text.contains('alpine_python')
}

fn test_image_binds_minirootfs_receipt_to_the_matches() ! {
	work := workspace()!
	defer { os.rmdir_all(work) or {} }
	original := work + '/alpine-minirootfs-3.21.7-x86_64.tar.gz'
	mut archive := tarcore.create_gzip(original)!
	defer { archive.close() }
	for name, text in {
		'lib/apk/db/installed': 'P:example\nV:1-r0\nA:x86_64\nL:MIT\n\n'
		'usr/bin/example': 'network binary'
		'etc/shadow': 'overwritten account file'
	} {
		archive.add(tarcore.Member{ name: name, size: text.len }, text.bytes())!
	}
	archive.finish()!
	archive.close_checked()!
	digest := artifact(original)!.sha256
	text := apkprovenance.record_minirootfs('x86_64', 'https://example.invalid/v3.21', original, digest)!
	path := work + '/initramfs.tar.gz'
	provenance_archive(path, { apkprovenance.minirootfs_receipt_path: text }, '')!
	image := capture_archive(path, Artifact{}, 'x86_64', none)!
	base := image.alpine_minirootfs or { return error('missing Alpine minirootfs receipt') }
	assert base.archive_sha256 == digest
	assert base.receipt_sha256 == sha256.hexhash(text)
	assert base.packages[0].license == 'MIT'
	assert base.matching_files == ['/usr/bin/example']
	mut refused := false
	capture_archive(path, Artifact{}, 'aarch64', none) or { refused = true }
	assert refused
}
