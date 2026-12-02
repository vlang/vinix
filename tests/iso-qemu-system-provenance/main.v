// SPDX-License-Identifier: GPL-2.0-or-later
module main

import apkprovenance
import crypto.sha256
import json2
import os
import tarcore

const emulator = '/usr/bin/qemu-system-aarch64'
const image_tool = '/usr/bin/qemu-img'
const x11_library = '/usr/lib/libX11.so.6.4.0'
const firmware = '/usr/share/qemu/edk2-arm-vars.fd'

struct ManifestMember {
	path   string
	sha256 string
}

struct Image {
	alpine_qemu_system ?apkprovenance.Layer
	members            []ManifestMember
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
		mode := if member_path in [emulator, image_tool] { 0o755 } else { 0o644 }
		archive.add(tarcore.Member{ name: member_path[1..], size: data.len, mode: mode }, data)!
	}
	archive.add(tarcore.Member{ name: apkprovenance.qemu_system_receipt_path[1..], size: receipt.len },
		receipt.bytes())!
	archive.finish()!
	archive.close_checked()!
}

fn qualify(manifest_tool string, staging string, state string) ! {
	if os.exists(state) || os.is_link(state) { return error('expected a new state directory') }
	receipt := os.read_file(staging + apkprovenance.qemu_system_receipt_path)!
	mut payloads := map[string][]u8{}
	mut digests := map[string]string{}
	for path in [emulator, image_tool, x11_library] {
		data := os.read_bytes(staging + path)!
		if data.len < 20 || data[..6] != [u8(0x7f), `E`, `L`, `F`, 2, 1]
			|| data[18] != 183 || data[19] != 0 {
			return error('staged payload is not AArch64 ELF: ${path}')
		}
		payloads[path] = data
		digests[path] = sha256.sum(data).hex()
	}
	vars := os.read_bytes(staging + firmware)!
	if vars.len == 0 { return error('empty staged firmware variables') }
	vars_digest := sha256.sum(vars).hex()
	payloads[firmware] = vars
	digests[firmware] = vars_digest
	staged := apkprovenance.match_image(receipt, 'aarch64', digests)!
	for package, path in {'qemu-system-aarch64': emulator, 'qemu-img': image_tool, 'libx11': x11_library} {
		if !staged.packages.any(it.package.name == package && it.package.license != ''
			&& it.matching_files == [path]) {
			return error('staged file does not match the licensed ${package} APK')
		}
	}
	if staged.packages.any(firmware in it.matching_files) {
		return error('host firmware was attributed to an Alpine APK')
	}
	payloads[x11_library] = 'fixture replacement for the shared X11 library'.bytes()
	git := os.find_abs_path_of_executable('git')!
	checkout := command([git, 'rev-parse', '--show-toplevel'])!.trim_space()
	commit := command([git, 'rev-parse', 'HEAD'])!.trim_space()
	compiler := os.find_abs_path_of_executable('v')!
	xorriso := os.find_abs_path_of_executable('xorriso')!
	root := os.join_path(state, 'root')
	os.mkdir_all(os.join_path(root, 'boot'))!
	fixture_archive(os.join_path(root, 'boot', 'initramfs.tar.gz'), payloads, receipt)!
	iso := os.join_path(state, 'qemu-system.iso')
	os.write_file(os.join_path(state, 'assembly.log'), command([xorriso, '-as', 'mkisofs', '-o',
		iso, root])!)!
	args := [manifest_tool, 'record', iso, 'aarch64', 'iso-preview-2026-12-02', 'preview',
		'https://github.com/vlang/vinix', checkout, commit, checkout + '/third_party/ui2', compiler]
	content := command(args)!
	if content != command(args)! { return error('image inventory changed on repeat capture') }
	image := json2.decode[Manifest](content)!.image
	layer := image.alpine_qemu_system or { return error('missing QEMU system receipt in the image manifest') }
	expected := staged.packages.map(apkprovenance.Match{
		package:        it.package
		matching_files: it.matching_files.filter(it != x11_library)
	})
	if layer.receipt_sha256 != staged.receipt_sha256 || layer.mirror != staged.mirror || layer.packages != expected {
		return error('wrong QEMU system receipt, package inventory or final payload matches')
	}
	if !image.members.any(it.path == firmware && it.sha256 == vars_digest) {
		return error('copied firmware is missing from the finished image inventory')
	}
	manifest := os.join_path(state, 'image.json')
	os.write_file(manifest, content)!
	print(command([manifest_tool, 'verify', iso, manifest])!)
	println('AArch64 QEMU matched both executables across ${layer.packages.len} APKs, omitted the replaced X11 library and inventoried the copied firmware')
}

fn main() {
	if os.args.len != 4 {
		eprintln('Usage: iso-qemu-system-provenance IMAGE_MANIFEST QEMU_SYSTEM_STAGING NEW_STATE_DIR')
		exit(2)
	}
	qualify(os.args[1], os.args[2], os.args[3]) or {
		eprintln(err)
		exit(1)
	}
}
