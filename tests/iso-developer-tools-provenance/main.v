// SPDX-License-Identifier: GPL-2.0-or-later
module main

import apkprovenance
import crypto.sha256
import json2
import os

const alpine_executables = {
	'bash':    '/bin/bash'
	'cmake':   '/usr/bin/cmake'
	'gdb':     '/usr/bin/gdb'
	'git':     '/usr/bin/git'
	'radare2': '/usr/bin/radare2'
}
const original_grep = '/bin/grep'
const staged_grep = '/usr/bin/grep'
const smoke_controller = '/root/python3-smoke'

struct Member {
	path   string
	type   string
	sha256 string
	target string
}

struct Image {
	alpine_developer_tools ?apkprovenance.Layer
	members                []Member
}

struct Manifest {
	image Image
}

fn command(args []string) !string {
	result := os.exec(args)
	if result.exit_code != 0 { return error('${args[0]} failed: ${result.output}') }
	return result.output
}

fn verify_overlay(image Image, staging string) ! {
	receipt_path := apkprovenance.developer_tools_receipt_path
	receipt := os.read_file(staging + receipt_path)!
	layer := image.alpine_developer_tools or { return error('missing developer tools provenance') }
	if layer.receipt_sha256 != sha256.hexhash(receipt) {
		return error('image did not retain the staged developer tools receipt')
	}
	for name, path in alpine_executables {
		if !layer.packages.any(it.package.name == name && it.package.architecture == 'aarch64'
			&& it.package.aports_commit.len == 40 && it.package.license != '' && path in it.matching_files) {
			return error('staged executable does not match the licensed ${name} APK: ${path}')
		}
	}
	for path in [staged_grep, smoke_controller, ...alpine_executables.values()] {
		data := os.read_bytes(staging + path)!
		if data.len < 20 || data[..6] != [u8(0x7f), `E`, `L`, `F`, 2, 1]
			|| data[18] != 183 || data[19] != 0 {
			return error('staged executable is not AArch64 ELF: ${path}')
		}
		digest := sha256.sum(data).hex()
		if !image.members.any(it.path == path && it.type == 'file' && it.sha256 == digest) {
			return error('missing or unexpected image inventory digest: ${path}')
		}
	}
	for package in layer.packages {
		if package.matching_files.any(it in [original_grep, staged_grep, smoke_controller]!) {
			return error('a relocated or locally built executable was attributed to ${package.package.name}')
		}
	}
	if image.members.any(it.path == original_grep) {
		return error('the developer overlay did not relocate the GNU grep entry')
	}
	if !image.members.any(it.path == '/usr/bin/ninja' && it.type == 'symlink' && it.target == 'samu') {
		return error('the developer overlay lost its Ninja command alias')
	}
	println('DEVELOPER TOOLS PROVENANCE PASS: ${layer.packages.len} APKs and ${image.members.len} image entries')
}

fn qualify(manifest_tool string, staging string, kernel string, state string) ! {
	if os.exists(state) || os.is_link(state) { return error('expected a new state directory') }
	state_path := os.abs_path(state)
	os.mkdir(state_path)!
	initramfs := os.join_path(state_path, 'initramfs.tar')
	command(['env', 'COPYFILE_DISABLE=1', 'tar', '--format=ustar', '-cf', initramfs, '-C', staging,
		'.'])!
	checkout := command(['git', 'rev-parse', '--show-toplevel'])!.trim_space()
	iso := os.join_path(state_path, 'developer-tools.iso')
	assembly := command(['env', 'VINIX_AARCH64_ISO_BUILD_DIR=${state_path}/assembly',
		'VINIX_AARCH64_KERNEL=${kernel}', 'VINIX_AARCH64_INITRAMFS=${initramfs}',
		'VINIX_AARCH64_ISO=${iso}', checkout + '/build-support/build-aarch64-iso.sh'])!
	os.write_file(os.join_path(state_path, 'assembly.log'), assembly)!
	commit := command(['git', 'rev-parse', 'HEAD'])!.trim_space()
	compiler := os.find_abs_path_of_executable('v')!
	args := [manifest_tool, 'record', iso, 'aarch64', 'iso-preview-2026-12-03', 'preview',
		'https://github.com/vlang/vinix', checkout, commit, checkout + '/third_party/ui2', compiler]
	content := command(args)!
	if content != command(args)! { return error('image inventory changed on repeat capture') }
	verify_overlay(json2.decode[Manifest](content)!.image, staging)!
	manifest := os.join_path(state_path, 'image.json')
	os.write_file(manifest, content)!
	print(command([manifest_tool, 'verify', iso, manifest])!)
}

fn main() {
	if os.args.len != 5 {
		eprintln('Usage: iso-developer-tools-provenance IMAGE_MANIFEST STAGING AARCH64_KERNEL NEW_STATE_DIR')
		exit(2)
	}
	qualify(os.args[1], os.args[2], os.args[3], os.args[4]) or {
		eprintln(err)
		exit(1)
	}
}
