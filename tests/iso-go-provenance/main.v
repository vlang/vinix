// SPDX-License-Identifier: GPL-2.0-or-later
module main

import apkprovenance
import crypto.sha256
import json2
import os
import tarcore

const go_path = '/usr/lib/go/bin/go'
const gofmt_path = '/usr/lib/go/bin/gofmt'

struct Image {
	alpine_go apkprovenance.Layer
}

struct Manifest {
	image Image
}

fn command(executable string, args []string) !string {
	mut child := os.new_process(executable)
	defer { child.close() }
	child.set_args(args)
	child.set_redirect_stdio_merged()
	child.run()
	output := child.stdout_slurp()
	child.wait()
	if child.code != 0 { return error('${os.file_name(executable)} failed: ${output}') }
	return output
}

fn go_matches(layer apkprovenance.Layer) ![]string {
	for item in layer.packages {
		if item.package.name == 'go' { return item.matching_files }
	}
	return error('missing Go APK in the receipt')
}

fn fixture_archive(path string, compiler []u8, receipt string) ! {
	mut archive := tarcore.create_gzip(path)!
	defer { archive.close() }
	replacement := 'fixture replacement for gofmt'.bytes()
	archive.add(tarcore.Member{ name: go_path[1..], size: compiler.len, mode: 0o755 }, compiler)!
	archive.add(tarcore.Member{ name: gofmt_path[1..], size: replacement.len, mode: 0o755 }, replacement)!
	archive.add(tarcore.Member{ name: apkprovenance.go_receipt_path[1..], size: receipt.len }, receipt.bytes())!
	archive.finish()!
	archive.close_checked()!
}

fn qualify(manifest_tool string, staging string, state string) ! {
	if os.exists(state) { return error('expected a new state directory') }
	receipt := os.read_file(staging + apkprovenance.go_receipt_path)!
	compiler := os.read_bytes(staging + go_path)!
	formatter := os.read_bytes(staging + gofmt_path)!
	staged := apkprovenance.match_image(receipt, 'aarch64', {
		go_path:    sha256.sum(compiler).hex()
		gofmt_path: sha256.sum(formatter).hex()
	})!
	if go_matches(staged)! != [go_path, gofmt_path] {
		return error('the staged Go and gofmt binaries must match their Go APK')
	}
	git := os.find_abs_path_of_executable('git')!
	checkout := command(git, ['rev-parse', '--show-toplevel'])!.trim_space()
	commit := command(git, ['rev-parse', 'HEAD'])!.trim_space()
	iso_root := os.join_path(state, 'iso-root')
	os.mkdir_all(os.join_path(iso_root, 'boot'))!
	fixture_archive(os.join_path(iso_root, 'boot', 'initramfs.tar.gz'), compiler, receipt)!
	iso := os.join_path(state, 'go-provenance.iso')
	xorriso := os.find_abs_path_of_executable('xorriso')!
	assembly_log := command(xorriso, ['-as', 'mkisofs', '-o', iso, iso_root])!
	os.write_file(os.join_path(state, 'assembly.log'), assembly_log)!
	args := ['record', iso, 'aarch64', 'iso-preview-2026-12-01', 'preview',
		'https://github.com/vlang/vinix', checkout, commit, checkout + '/third_party/ui2',
		os.find_abs_path_of_executable('v')!]
	content := command(manifest_tool, args)!
	if content != command(manifest_tool, args)! {
		return error('image manifest changed on repeat capture')
	}
	layer := json2.decode[Manifest](content)!.image.alpine_go
	if layer.receipt_sha256 != sha256.hexhash(receipt) || layer.packages.len != staged.packages.len
		|| go_matches(layer)! != [go_path] {
		return error('wrong Go receipt digest, package inventory or ISO payload matches')
	}
	manifest_path := os.join_path(state, 'manifest.json')
	os.write_file(manifest_path, content)!
	print(command(manifest_tool, ['verify', iso, manifest_path])!)
	println('aarch64: ${layer.packages.len} Alpine Go APKs, original go matched, replaced gofmt excluded')
}

fn main() {
	if os.args.len != 4 {
		eprintln('Usage: iso-go-provenance IMAGE_MANIFEST GO_STAGING NEW_STATE_DIR')
		exit(2)
	}
	qualify(os.args[1], os.args[2], os.args[3]) or {
		eprintln(err)
		exit(1)
	}
}
