// SPDX-License-Identifier: GPL-2.0-or-later
module main

import apkprovenance
import crypto.sha256
import imagepatch
import json2
import os
import tarcore

const browser = '/usr/lib/chromium/chromium'
const browser_alias = '/usr/lib/chromium/chrome'
const resource = '/usr/lib/chromium/chrome_100_percent.pak'

struct Member {
	path   string
	sha256 string
}

struct Image {
	alpine_chromium ?apkprovenance.Layer
	members         []Member
}

struct Manifest {
	image Image
}

fn command(args []string) !string {
	result := os.exec(args)
	if result.exit_code != 0 {
		return error('${args[0]} failed: ${result.output}')
	}
	return result.output
}

fn fixture_archive(path string, executable []u8, resource_pack []u8, receipt string) ! {
	mut archive := tarcore.create_gzip(path)!
	defer { archive.close() }
	archive.add(tarcore.Member{ name: browser[1..], size: executable.len, mode: 0o755 }, executable)!
	archive.add(tarcore.Member{ name: browser_alias[1..], kind: `1`, linkname: browser[1..] }, []u8{})!
	archive.add(tarcore.Member{ name: resource[1..], size: resource_pack.len }, resource_pack)!
	archive.add(tarcore.Member{ name: apkprovenance.chromium_receipt_path[1..], size: receipt.len },
		receipt.bytes())!
	archive.finish()!
	archive.close_checked()!
}

fn qualify(manifest_tool string, staging string, state string) ! {
	if os.exists(state) {
		return error('expected a new state directory')
	}
	receipt := os.read_file(staging + apkprovenance.chromium_receipt_path)!
	mut executable := os.read_bytes(staging + browser)!
	resource_pack := os.read_bytes(staging + resource)!
	if executable.len < 20 || executable[..6] != [u8(0x7f), `E`, `L`, `F`, 2, 1]
		|| executable[18] != 183 || executable[19] != 0 {
		return error('the staged Chromium executable is not an AArch64 ELF')
	}
	original_digest := sha256.sum(executable).hex()
	staged := apkprovenance.match_image(receipt, 'aarch64', {
		browser:  original_digest
		resource: sha256.sum(resource_pack).hex()
	})!
	if !staged.packages.any(it.package.name == 'chromium' && it.package.license != ''
		&& it.matching_files == [resource, browser]) {
		return error('the staged executable and resource pack must match the licensed Chromium APK')
	}
	git := os.find_abs_path_of_executable('git')!
	checkout := command([git, 'rev-parse', '--show-toplevel'])!.trim_space()
	commit := command([git, 'rev-parse', 'HEAD'])!.trim_space()
	compiler := os.find_abs_path_of_executable('v')!
	xorriso := os.find_abs_path_of_executable('xorriso')!
	imagepatch.interpreter(mut executable, '/lib/ld-musl-aarch64.so.1', '/lib/ld-chromium.so.1')!
	patched_digest := sha256.sum(executable).hex()
	if patched_digest == original_digest {
		return error('the desktop interpreter rewrite must change the browser digest')
	}
	root := os.join_path(state, 'root')
	os.mkdir_all(os.join_path(root, 'boot'))!
	fixture_archive(os.join_path(root, 'boot', 'initramfs.tar.gz'), executable, resource_pack, receipt)!
	iso := os.join_path(state, 'chromium.iso')
	assembly := command([xorriso, '-as', 'mkisofs', '-o', iso, root])!
	os.write_file(os.join_path(state, 'assembly.log'), assembly)!
	args := [manifest_tool, 'record', iso, 'aarch64', 'iso-preview-2026-12-02', 'preview',
		'https://github.com/vlang/vinix', checkout, commit, checkout + '/third_party/ui2', compiler]
	content := command(args)!
	if content != command(args)! {
		return error('image inventory changed on repeat capture')
	}
	image := json2.decode[Manifest](content)!.image
	layer := image.alpine_chromium or {
		return error('missing Chromium receipt in the image manifest')
	}
	mut expected := []apkprovenance.Match{cap: staged.packages.len}
	for entry in staged.packages {
		expected << apkprovenance.Match{
			package:        entry.package
			matching_files: entry.matching_files.filter(it != browser)
		}
	}
	if layer.receipt_sha256 != staged.receipt_sha256 || layer.mirror != staged.mirror
		|| layer.packages != expected
		|| !image.members.any(it.path == browser && it.sha256 == patched_digest) {
		return error('wrong Chromium receipt, package inventory or final payload matches')
	}
	manifest := os.join_path(state, 'image.json')
	os.write_file(manifest, content)!
	print(command([manifest_tool, 'verify', iso, manifest])!)
	println('AArch64 Chromium matched the resource pack and excluded the interpreter-patched executable across ${layer.packages.len} APKs')
}

fn main() {
	if os.args.len != 4 {
		eprintln('Usage: iso-chromium-provenance IMAGE_MANIFEST CHROMIUM_STAGING NEW_STATE_DIR')
		exit(2)
	}
	qualify(os.args[1], os.args[2], os.args[3]) or {
		eprintln(err)
		exit(1)
	}
}
