// SPDX-License-Identifier: GPL-2.0-or-later
module main

import apkprovenance
import crypto.sha256
import json2
import os
import tarcore

const java_path = '/usr/lib/jvm/java-25-openjdk/bin/java'
const javac_path = '/usr/lib/jvm/java-25-openjdk/bin/javac'

struct Image {
	alpine_java ?apkprovenance.Layer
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

fn matched_paths(layer apkprovenance.Layer) []string {
	mut paths := []string{}
	for item in layer.packages { paths << item.matching_files }
	paths.sort()
	return paths
}

fn fixture_archive(path string, runtime []u8, receipt string) ! {
	mut archive := tarcore.create_gzip(path)!
	defer { archive.close() }
	replacement := 'fixture replacement for javac'.bytes()
	archive.add(tarcore.Member{ name: java_path[1..], size: runtime.len, mode: 0o755 }, runtime)!
	archive.add(tarcore.Member{ name: javac_path[1..], size: replacement.len, mode: 0o755 }, replacement)!
	if receipt != '' {
		archive.add(tarcore.Member{ name: apkprovenance.java_receipt_path[1..], size: receipt.len }, receipt.bytes())!
	}
	archive.finish()!
	archive.close_checked()!
}

fn qualify(manifest_tool string, staging string, state string) ! {
	if os.exists(state) { return error('expected a new state directory') }
	receipt := os.read_file(staging + apkprovenance.java_receipt_path)!
	runtime := os.read_bytes(staging + java_path)!
	compiler := os.read_bytes(staging + javac_path)!
	staged := apkprovenance.match_image(receipt, 'aarch64', {
		java_path:  sha256.sum(runtime).hex()
		javac_path: sha256.sum(compiler).hex()
	})!
	if matched_paths(staged) != [java_path, javac_path] {
		return error('the staged Java launcher and compiler must match their OpenJDK APKs')
	}
	git := os.find_abs_path_of_executable('git')!
	checkout := command(git, ['rev-parse', '--show-toplevel'])!.trim_space()
	commit := command(git, ['rev-parse', 'HEAD'])!.trim_space()
	compiler_path := os.find_abs_path_of_executable('v')!
	xorriso := os.find_abs_path_of_executable('xorriso')!
	for name in ['openjdk', 'legacy'] {
		root := os.join_path(state, name + '-root')
		os.mkdir_all(os.join_path(root, 'boot'))!
		fixture_archive(os.join_path(root, 'boot', 'initramfs.tar.gz'), runtime,
			if name == 'legacy' { '' } else { receipt })!
		iso := os.join_path(state, name + '.iso')
		assembly := command(xorriso, ['-as', 'mkisofs', '-o', iso, root])!
		os.write_file(os.join_path(state, name + '-assembly.log'), assembly)!
		args := ['record', iso, 'aarch64', 'iso-preview-2026-12-02', 'preview',
			'https://github.com/vlang/vinix', checkout, commit, checkout + '/third_party/ui2',
			compiler_path]
		content := command(manifest_tool, args)!
		if content != command(manifest_tool, args)! {
			return error('image manifest changed on repeat capture')
		}
		if name == 'legacy' {
			if content.contains('"alpine_java"') {
				return error('legacy image gained a Java receipt')
			}
		} else {
			layer := json2.decode[Manifest](content)!.image.alpine_java or {
				return error('missing OpenJDK receipt in the ISO manifest')
			}
			if layer.receipt_sha256 != staged.receipt_sha256 || layer.packages.len != staged.packages.len
				|| matched_paths(layer) != [java_path] {
				return error('wrong OpenJDK receipt digest, package inventory or ISO payload matches')
			}
		}
		manifest_path := os.join_path(state, name + '-manifest.json')
		os.write_file(manifest_path, content)!
		print(command(manifest_tool, ['verify', iso, manifest_path])!)
	}
	println('aarch64 OpenJDK receipt matched java and excluded replaced javac across ${staged.packages.len} APKs')
}

fn main() {
	if os.args.len != 4 {
		eprintln('Usage: iso-java-provenance IMAGE_MANIFEST JAVA_STAGING NEW_STATE_DIR')
		exit(2)
	}
	qualify(os.args[1], os.args[2], os.args[3]) or {
		eprintln(err)
		exit(1)
	}
}
