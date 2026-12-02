// SPDX-License-Identifier: GPL-2.0-or-later
module main

import apkprovenance
import crypto.sha256
import json2
import os
import tarcore

const translator64 = '/usr/bin/qemu-x86_64'
const translator32 = '/usr/bin/qemu-i386'
const launchers = ['/usr/bin/run-x86-64', '/usr/bin/run-x86-32']!

struct Member {
	path   string
	sha256 string
}

struct Image {
	alpine_qemu_user ?apkprovenance.Layer
	members          []Member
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
		archive.add(tarcore.Member{ name: member_path[1..], size: data.len, mode: 0o755 }, data)!
	}
	archive.add(tarcore.Member{ name: apkprovenance.qemu_user_receipt_path[1..], size: receipt.len, mode: 0o644 },
		receipt.bytes())!
	archive.finish()!
	archive.close_checked()!
}

fn verify_iso(manifest_tool string, state string, payloads map[string][]u8, receipt string,
	expected apkprovenance.Layer) ! {
	boot := os.join_path(state, 'root', 'boot')
	os.mkdir_all(boot)!
	fixture_archive(os.join_path(boot, 'initramfs.tar.gz'), payloads, receipt)!
	iso := os.join_path(state, 'qemu-user.iso')
	os.write_file(os.join_path(state, 'assembly.log'), command(['xorriso', '-as', 'mkisofs', '-o',
		iso, os.dir(boot)])!)!
	checkout := command(['git', 'rev-parse', '--show-toplevel'])!.trim_space()
	commit := command(['git', 'rev-parse', 'HEAD'])!.trim_space()
	compiler := os.find_abs_path_of_executable('v')!
	args := [manifest_tool, 'record', iso, 'aarch64', 'iso-preview-2026-12-03', 'preview',
		'https://github.com/vlang/vinix', checkout, commit, checkout + '/third_party/ui2', compiler]
	content := command(args)!
	if content != command(args)! { return error('image inventory changed on repeat capture') }
	image := json2.decode[Manifest](content)!.image
	layer := image.alpine_qemu_user or { return error('missing QEMU user receipt in the image manifest') }
	if layer != expected { return error('wrong QEMU user receipt, package inventory or executable matches') }
	for path, data in payloads {
		digest := sha256.sum(data).hex()
		if !image.members.any(it.path == path && it.sha256 == digest) {
			return error('missing or unexpected image inventory digest: ${path}')
		}
	}
	manifest := os.join_path(state, 'image.json')
	os.write_file(manifest, content)!
	print(command([manifest_tool, 'verify', iso, manifest])!)
}

fn qualify(manifest_tool string, staging string, state string) ! {
	if os.exists(state) || os.is_link(state) { return error('expected a new state directory') }
	receipt := os.read_file(staging + apkprovenance.qemu_user_receipt_path)!
	mut payloads := map[string][]u8{}
	mut digests := map[string]string{}
	for path in [translator64, translator32] {
		data := os.read_bytes(staging + path)!
		if data.len < 20 || data[..6] != [u8(0x7f), `E`, `L`, `F`, 2, 1]
			|| data[18] != 183 || data[19] != 0 {
			return error('staged translator is not AArch64 ELF: ${path}')
		}
		payloads[path] = data
		digests[path] = sha256.sum(data).hex()
	}
	for path in launchers {
		data := os.read_bytes(staging + path)!
		if data.len == 0 { return error('empty translator launcher: ${path}') }
		payloads[path] = data
		digests[path] = sha256.sum(data).hex()
	}
	staged := apkprovenance.match_image(receipt, 'aarch64', digests)!
	if staged.packages.len != 2 { return error('expected the two translator APKs') }
	for path in [translator64, translator32] {
		name := os.file_name(path)
		if !staged.packages.any(it.package.name == name && it.package.architecture == 'aarch64'
			&& it.package.license != '' && it.matching_files == [path]) {
			return error('staged executable does not match the licensed ${name} APK')
		}
	}
	verify_iso(manifest_tool, os.join_path(state, 'packaged'), payloads, receipt, staged)!
	payloads[translator64] = 'fixture replacement for the x86-64 translator'.bytes()
	expected := apkprovenance.Layer{
		...staged
		packages: staged.packages.map(apkprovenance.Match{
			package: it.package
			matching_files: it.matching_files.filter(it != translator64)
		})
	}
	verify_iso(manifest_tool, os.join_path(state, 'overlaid'), payloads, receipt, expected)!
	println('QEMU USER PROVENANCE PASS: both AArch64 translators match their APKs; the replacement and launchers are inventoried independently')
}

fn main() {
	if os.args.len != 4 {
		eprintln('Usage: iso-qemu-user-provenance IMAGE_MANIFEST TRANSLATOR_STAGING NEW_STATE_DIR')
		exit(2)
	}
	qualify(os.args[1], os.args[2], os.args[3]) or {
		eprintln(err)
		exit(1)
	}
}
