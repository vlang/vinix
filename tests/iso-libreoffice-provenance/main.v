// SPDX-License-Identifier: GPL-2.0-or-later
module main

import apkprovenance
import crypto.sha256
import json2
import os
import tarcore

const office = '/usr/lib/libreoffice/program/soffice.bin'
const writer = '/usr/lib/libreoffice/program/libmswordlo.so'
const gtk = '/usr/lib/libreoffice/program/libvclplug_gtk3lo.so'
const license_notice = '/usr/lib/libreoffice/LICENSE'
const shared_dependency = '/usr/bin/python3.12'

struct Image {
	alpine_libreoffice ?apkprovenance.Layer
}

struct Manifest {
	image Image
}

fn command(args []string) !string {
	result := os.exec(args)
	if result.exit_code != 0 { return error('${args[0]} failed: ${result.output}') }
	return result.output
}

fn fixture_archive(path string, payloads map[string][]u8, receipt string) ! {
	mut archive := tarcore.create_gzip(path)!
	defer { archive.close() }
	for member_path, data in payloads {
		mode := if member_path == license_notice { 0o644 } else { 0o755 }
		archive.add(tarcore.Member{ name: member_path[1..], size: data.len, mode: mode }, data)!
	}
	archive.add(tarcore.Member{ name: apkprovenance.libreoffice_receipt_path[1..], size: receipt.len },
		receipt.bytes())!
	archive.finish()!
	archive.close_checked()!
}

fn qualify(manifest_tool string, staging string, state string) ! {
	if os.exists(state) || os.is_link(state) { return error('expected a new state directory') }
	receipt := os.read_file(staging + apkprovenance.libreoffice_receipt_path)!
	mut payloads := map[string][]u8{}
	mut digests := map[string]string{}
	for path in [office, writer, gtk, shared_dependency] {
		data := os.read_bytes(staging + path)!
		if data.len < 20 || data[..6] != [u8(0x7f), `E`, `L`, `F`, 2, 1]
			|| data[18] != 183 || data[19] != 0 {
			return error('staged payload is not AArch64 ELF: ${path}')
		}
		payloads[path] = data
		digests[path] = sha256.sum(data).hex()
	}
	notice := os.read_bytes(staging + license_notice)!
	payloads[license_notice] = notice
	digests[license_notice] = sha256.sum(notice).hex()
	staged := apkprovenance.match_image(receipt, 'aarch64', digests)!
	for package, paths in {
		'libreoffice-common': [license_notice, office]
		'libreoffice-writer': [writer]
		'libreoffice-gtk':    [gtk]
		'python3':            [shared_dependency]
	} {
		if !staged.packages.any(it.package.name == package && it.package.license != ''
			&& it.matching_files == paths) {
			return error('staged files do not match the licensed ${package} APK')
		}
	}
	payloads[shared_dependency] = 'fixture replacement for the packaged Python interpreter'.bytes()
	git := os.find_abs_path_of_executable('git')!
	checkout := command([git, 'rev-parse', '--show-toplevel'])!.trim_space()
	commit := command([git, 'rev-parse', 'HEAD'])!.trim_space()
	compiler := os.find_abs_path_of_executable('v')!
	xorriso := os.find_abs_path_of_executable('xorriso')!
	root := os.join_path(state, 'root')
	os.mkdir_all(os.join_path(root, 'boot'))!
	fixture_archive(os.join_path(root, 'boot', 'initramfs.tar.gz'), payloads, receipt)!
	iso := os.join_path(state, 'libreoffice.iso')
	os.write_file(os.join_path(state, 'assembly.log'), command([xorriso, '-as', 'mkisofs', '-o',
		iso, root])!)!
	args := [manifest_tool, 'record', iso, 'aarch64', 'iso-preview-2026-12-02', 'preview',
		'https://github.com/vlang/vinix', checkout, commit, checkout + '/third_party/ui2', compiler]
	content := command(args)!
	if content != command(args)! { return error('image inventory changed on repeat capture') }
	layer := json2.decode[Manifest](content)!.image.alpine_libreoffice or {
		return error('missing LibreOffice receipt in the image manifest')
	}
	expected := staged.packages.map(apkprovenance.Match{
		package:        it.package
		matching_files: it.matching_files.filter(it != shared_dependency)
	})
	if layer.receipt_sha256 != staged.receipt_sha256 || layer.mirror != staged.mirror
		|| layer.packages != expected {
		return error('wrong LibreOffice receipt, package inventory or final payload matches')
	}
	manifest := os.join_path(state, 'image.json')
	os.write_file(manifest, content)!
	print(command([manifest_tool, 'verify', iso, manifest])!)
	println('AArch64 LibreOffice matched its executable, license notice, Writer library and GTK plugin across ${layer.packages.len} APKs and excluded the replaced interpreter')
}

fn main() {
	if os.args.len != 4 {
		eprintln('Usage: iso-libreoffice-provenance IMAGE_MANIFEST LIBREOFFICE_STAGING NEW_STATE_DIR')
		exit(2)
	}
	qualify(os.args[1], os.args[2], os.args[3]) or {
		eprintln(err)
		exit(1)
	}
}
