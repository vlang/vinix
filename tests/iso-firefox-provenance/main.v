// SPDX-License-Identifier: GPL-2.0-or-later
module main

import apkprovenance
import crypto.sha256
import json2
import os
import tarcore

struct Image {
	alpine_firefox ?apkprovenance.Layer
}

struct Manifest {
	image Image
}

fn command(args []string) !string {
	result := os.exec(args)
	if result.exit_code != 0 { return error('${args[0]} failed: ${result.output}') }
	return result.output
}

fn matches(layer apkprovenance.Layer) []string {
	mut paths := []string{}
	for item in layer.packages { paths << item.matching_files }
	paths.sort()
	return paths
}

fn browser_path(staging string) !string {
	for name in ['firefox-esr', 'firefox'] {
		path := '/usr/lib/${name}/${name}'
		if os.is_executable(staging + path) { return path }
	}
	return error('no Firefox application executable in the staging directory')
}

fn fixture_archive(path string, browser string, executable []u8, configuration string,
	receipt string) ! {
	mut archive := tarcore.create_gzip(path)!
	defer { archive.close() }
	replacement := 'fixture replacement for Firefox application.ini'.bytes()
	archive.add(tarcore.Member{ name: browser[1..], size: executable.len, mode: 0o755 }, executable)!
	archive.add(tarcore.Member{ name: configuration[1..], size: replacement.len }, replacement)!
	archive.add(tarcore.Member{ name: apkprovenance.firefox_receipt_path[1..], size: receipt.len },
		receipt.bytes())!
	archive.finish()!
	archive.close_checked()!
}

fn qualify(manifest_tool string, architecture string, staging string, state string) ! {
	if architecture !in ['aarch64', 'x86_64'] { return error('expected aarch64 or x86_64') }
	if os.exists(state) { return error('expected a new state directory') }
	browser := browser_path(staging)!
	configuration := os.dir(browser) + '/application.ini'
	receipt := os.read_file(staging + apkprovenance.firefox_receipt_path)!
	executable := os.read_bytes(staging + browser)!
	staged := apkprovenance.match_image(receipt, architecture, {
		browser:       sha256.sum(executable).hex()
		configuration: sha256.sum(os.read_bytes(staging + configuration)!).hex()
	})!
	if !staged.packages.any(it.matching_files == [configuration, browser] && it.package.license != '') {
		return error('expected both staged browser files from the licensed Firefox APK')
	}
	git := os.find_abs_path_of_executable('git')!
	checkout := command([git, 'rev-parse', '--show-toplevel'])!.trim_space()
	commit := command([git, 'rev-parse', 'HEAD'])!.trim_space()
	compiler := os.find_abs_path_of_executable('v')!
	xorriso := os.find_abs_path_of_executable('xorriso')!
	root := os.join_path(state, 'root')
	os.mkdir_all(os.join_path(root, 'boot'))!
	fixture_archive(os.join_path(root, 'boot', 'initramfs.tar.gz'), browser, executable,
		configuration, receipt)!
	iso := os.join_path(state, 'firefox.iso')
	assembly := command([xorriso, '-as', 'mkisofs', '-o', iso, root])!
	os.write_file(os.join_path(state, 'assembly.log'), assembly)!
	args := [manifest_tool, 'record', iso, architecture, 'iso-preview-2026-12-02', 'preview',
		'https://github.com/vlang/vinix', checkout, commit, checkout + '/third_party/ui2', compiler]
	content := command(args)!
	if content != command(args)! { return error('image inventory changed on repeat capture') }
	layer := json2.decode[Manifest](content)!.image.alpine_firefox or {
		return error('missing Firefox receipt in the image manifest')
	}
	if layer.receipt_sha256 != staged.receipt_sha256 || layer.packages.len != staged.packages.len
		|| matches(layer) != [browser] {
		return error('wrong Firefox receipt, package inventory or final payload matches')
	}
	manifest := os.join_path(state, 'image.json')
	os.write_file(manifest, content)!
	print(command([manifest_tool, 'verify', iso, manifest])!)
	println('${architecture} Firefox receipt matched ${browser} and excluded the replaced application.ini across ${layer.packages.len} APKs')
}

fn main() {
	if os.args.len != 5 {
		eprintln('Usage: iso-firefox-provenance IMAGE_MANIFEST ARCH FIREFOX_STAGING NEW_STATE_DIR')
		exit(2)
	}
	qualify(os.args[1], os.args[2], os.args[3], os.args[4]) or {
		eprintln(err)
		exit(1)
	}
}
