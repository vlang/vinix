// SPDX-License-Identifier: GPL-2.0-or-later
module main

import apkprovenance
import crypto.sha256
import json2
import os
import tarcore

const ruby_path = '/usr/bin/ruby'
const rake_path = '/usr/bin/rake'

struct ProvenanceImage {
	alpine_ruby apkprovenance.Layer
}

struct ProvenanceManifest {
	image ProvenanceImage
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

fn matching_files(layer apkprovenance.Layer, package string) ![]string {
	for item in layer.packages {
		if item.package.name == package { return item.matching_files }
	}
	return error('missing provenance for ${package}')
}

fn fixture_archive(path string, ruby []u8, receipt string) ! {
	mut archive := tarcore.create_gzip(path)!
	defer { archive.close() }
	replacement := 'fixture replacement for rake'.bytes()
	for name, bytes in {
		ruby_path:                       ruby
		rake_path:                       replacement
		apkprovenance.ruby_receipt_path: receipt.bytes()
	} {
		archive.add(tarcore.Member{ name: name[1..], size: bytes.len }, bytes)!
	}
	archive.finish()!
	archive.close_checked()!
}

fn qualify(manifest_tool string, staging string, state string) ! {
	if os.exists(state) { return error('expected a new state directory') }
	receipt := os.read_file(staging + apkprovenance.ruby_receipt_path)!
	ruby := os.read_bytes(staging + ruby_path)!
	rake := os.read_bytes(staging + rake_path)!
	staged := apkprovenance.match_image(receipt, 'aarch64', {
		ruby_path: sha256.sum(ruby).hex()
		rake_path: sha256.sum(rake).hex()
	})!
	if matching_files(staged, 'ruby')! != [ruby_path] || matching_files(staged, 'ruby-rake')! != [rake_path] {
		return error('the staged Ruby and Rake bytes must match their APK payloads')
	}
	git := os.find_abs_path_of_executable('git')!
	xorriso := os.find_abs_path_of_executable('xorriso')!
	compiler := os.find_abs_path_of_executable('v')!
	root := command(git, ['rev-parse', '--show-toplevel'])!.trim_space()
	commit := command(git, ['rev-parse', 'HEAD'])!.trim_space()
	iso_root := os.join_path(state, 'iso-root')
	os.mkdir_all(os.join_path(iso_root, 'boot'))!
	fixture_archive(os.join_path(iso_root, 'boot', 'initramfs.tar.gz'), ruby, receipt)!
	iso := os.join_path(state, 'ruby-provenance.iso')
	assembly_log := command(xorriso, ['-as', 'mkisofs', '-o', iso, iso_root])!
	os.write_file(os.join_path(state, 'assembly.log'), assembly_log)!
	args := ['record', iso, 'aarch64', 'iso-preview-2026-12-01', 'preview',
		'https://github.com/vlang/vinix', root, commit, root + '/third_party/ui2', compiler]
	content := command(manifest_tool, args)!
	if content != command(manifest_tool, args)! {
		return error('image manifest changed on repeat capture')
	}
	layer := json2.decode[ProvenanceManifest](content)!.image.alpine_ruby
	if layer.receipt_sha256 != sha256.hexhash(receipt) || layer.packages.len != staged.packages.len
		|| matching_files(layer, 'ruby')! != [ruby_path] || matching_files(layer, 'ruby-rake')!.len != 0 {
		return error('wrong Ruby receipt digest, package inventory or ISO payload matches')
	}
	manifest_path := os.join_path(state, 'manifest.json')
	os.write_file(manifest_path, content)!
	print(command(manifest_tool, ['verify', iso, manifest_path])!)
	println('aarch64: ${layer.packages.len} Alpine Ruby APKs, original ruby matched, replaced rake excluded')
}

fn main() {
	if os.args.len != 4 {
		eprintln('Usage: iso-ruby-provenance IMAGE_MANIFEST RUBY_STAGING NEW_STATE_DIR')
		exit(2)
	}
	qualify(os.args[1], os.args[2], os.args[3]) or {
		eprintln(err)
		exit(1)
	}
}
