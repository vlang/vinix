// SPDX-License-Identifier: GPL-2.0-or-later
module main

import apkprovenance
import crypto.sha256
import json2
import os
import tarcore

const tcc = '/usr/bin/tcc'
const shared_library = '/usr/lib/libtcc.so'
const compiler_header = '/usr/lib/tcc/include/stdatomic.h'
const runtime_archive = '/usr/lib/tcc/libtcc1.a'
const patched_header = '/usr/lib/tcc/include/stddef.h'
const payloads = [tcc, shared_library, compiler_header, runtime_archive, patched_header]!
const packages = ['tcc', 'tcc-dev', 'tcc-libs', 'tcc-libs-static']

struct Member {
	path   string
	sha256 string
}

struct Image {
	alpine_tcc ?apkprovenance.Layer
	members    []Member
}

struct Manifest {
	image Image
}

fn command(args []string) !string {
	result := os.exec(args)
	if result.exit_code != 0 { return error('${args[0]} failed: ${result.output}') }
	return result.output
}

fn fixture_archive(path string, staging string, architecture string, receipt string) !map[string]string {
	mut archive := tarcore.create_gzip(path)!
	defer { archive.close() }
	mut digests := map[string]string{}
	machine := if architecture == 'aarch64' { u8(183) } else { u8(62) }
	for member in payloads {
		if (os.lstat(staging + member)!).get_filetype() != .regular {
			return error('expected a regular staged file: ${member}')
		}
		data := os.read_bytes(staging + member)!
		if member == tcc && (data.len < 20 || data[..6] != [u8(0x7f), `E`, `L`, `F`, 2, 1]
			|| data[18] != machine || data[19] != 0) {
			return error('staged TCC has the wrong ELF architecture')
		}
		if member == patched_header && !data.bytestr().contains('#define __DEFINED_wchar_t\n') {
			return error('staged TCC stddef.h lacks the Vinix integration guard')
		}
		digests[member] = sha256.sum(data).hex()
		mode := if member == tcc { 0o755 } else { 0o644 }
		archive.add(tarcore.Member{ name: member[1..], size: data.len, mode: mode }, data)!
	}
	archive.add(tarcore.Member{ name: apkprovenance.tcc_receipt_path[1..], size: receipt.len }, receipt.bytes())!
	archive.finish()!
	archive.close_checked()!
	return digests
}

fn qualify(manifest_tool string, architecture string, staging string, state string) ! {
	if architecture !in ['aarch64', 'x86_64'] { return error('expected aarch64 or x86_64') }
	if os.exists(state) || os.is_link(state) { return error('expected a new state directory') }
	receipt := os.read_file(staging + apkprovenance.tcc_receipt_path)!
	root := os.join_path(state, 'root')
	os.mkdir_all(os.join_path(root, 'boot'))!
	digests := fixture_archive(os.join_path(root, 'boot', 'initramfs.tar.gz'), staging, architecture, receipt)!
	staged := apkprovenance.match_image(receipt, architecture, digests)!
	if staged.packages.map(it.package.name) != packages
		|| staged.packages.any(it.package.license == '' || it.package.repository != 'community') {
		return error('expected four licensed TCC source APKs')
	}
	for name, member in {
		'tcc':             tcc
		'tcc-dev':         compiler_header
		'tcc-libs':        shared_library
		'tcc-libs-static': runtime_archive
	} {
		if !staged.packages.any(it.package.name == name && member in it.matching_files) {
			return error('staged file does not match the ${name} APK: ${member}')
		}
	}
	if staged.packages.any(patched_header in it.matching_files) {
		return error('patched stddef.h was attributed to an unmodified Alpine payload')
	}
	git := os.find_abs_path_of_executable('git')!
	checkout := command([git, 'rev-parse', '--show-toplevel'])!.trim_space()
	commit := command([git, 'rev-parse', 'HEAD'])!.trim_space()
	compiler := os.find_abs_path_of_executable('v')!
	xorriso := os.find_abs_path_of_executable('xorriso')!
	iso := os.join_path(state, 'tcc.iso')
	os.write_file(os.join_path(state, 'assembly.log'), command([xorriso, '-as', 'mkisofs', '-o',
		iso, root])!)!
	args := [manifest_tool, 'record', iso, architecture, 'iso-preview-2026-12-02', 'preview',
		'https://github.com/vlang/vinix', checkout, commit, checkout + '/third_party/ui2', compiler]
	content := command(args)!
	if content != command(args)! { return error('image inventory changed on repeat capture') }
	image := json2.decode[Manifest](content)!.image
	layer := image.alpine_tcc or { return error('missing TCC receipt in the image manifest') }
	if layer != staged {
		return error('wrong TCC receipt, package inventory or final payload matches')
	}
	if !image.members.any(it.path == patched_header && it.sha256 == digests[patched_header]) {
		return error('patched stddef.h is missing from the finished image inventory')
	}
	manifest := os.join_path(state, 'image.json')
	os.write_file(manifest, content)!
	print(command([manifest_tool, 'verify', iso, manifest])!)
	println('${architecture} TCC matched the executable, libraries and unchanged header across four APKs and inventoried the patched header separately')
}

fn main() {
	if os.args.len != 5 {
		eprintln('Usage: iso-tcc-provenance IMAGE_MANIFEST ARCH V_STAGING NEW_STATE_DIR')
		exit(2)
	}
	qualify(os.args[1], os.args[2], os.args[3], os.args[4]) or {
		eprintln(err)
		exit(1)
	}
}
