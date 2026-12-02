// SPDX-License-Identifier: GPL-2.0-or-later
module main

import apkprovenance
import crypto.sha256
import json2
import os
import tarcore

struct Image {
	alpine_python ?apkprovenance.Layer
}

struct Manifest {
	image Image
}

fn command(args []string) !string {
	result := os.exec(args)
	if result.exit_code != 0 { return error('${args[0]} failed: ${result.output}') }
	return result.output
}

fn interpreter_name(staging string) !string {
	names := os.ls(staging + '/usr/bin')!.filter(it.starts_with('python3.') && it.len > 8
		&& it[8..].bytes().all(it >= `0` && it <= `9`))
	if names.len != 1 { return error('expected one versioned interpreter in the Python stage') }
	return names[0]
}

fn fixture_archive(path string, interpreter string, executable []u8, library string,
	receipt string) ! {
	mut archive := tarcore.create_gzip(path)!
	defer { archive.close() }
	replacement := 'fixture replacement for the original CPython library'.bytes()
	archive.add(tarcore.Member{ name: interpreter[1..], size: executable.len, mode: 0o755 },
		executable)!
	archive.add(tarcore.Member{ name: library[1..], size: replacement.len }, replacement)!
	archive.add(tarcore.Member{ name: apkprovenance.python_receipt_path[1..], size: receipt.len },
		receipt.bytes())!
	archive.finish()!
	archive.close_checked()!
}

fn qualify(manifest_tool string, architecture string, staging string, state string) ! {
	if architecture !in ['aarch64', 'x86_64'] { return error('expected aarch64 or x86_64') }
	if os.exists(state) { return error('expected a new state directory') }
	name := interpreter_name(staging)!
	interpreter, library := '/usr/bin/' + name, '/usr/lib/lib${name}.so.1.0'
	receipt := os.read_file(staging + apkprovenance.python_receipt_path)!
	executable := os.read_bytes(staging + interpreter)!
	machine := if architecture == 'aarch64' { u8(183) } else { u8(62) }
	if executable.len < 20 || executable[..6] != [u8(0x7f), `E`, `L`, `F`, 2, 1]
		|| executable[18] != machine || executable[19] != 0 {
		return error('staged Python executable has the wrong ELF architecture')
	}
	staged := apkprovenance.match_image(receipt, architecture, {
		interpreter: sha256.sum(executable).hex()
		library:     sha256.sum(os.read_bytes(staging + library)!).hex()
	})!
	if !staged.packages.any(it.package.name == 'python3' && it.package.license != ''
		&& it.matching_files == [interpreter, library]) {
		return error('staged interpreter and library must match the licensed Python APK')
	}
	git := os.find_abs_path_of_executable('git')!
	checkout := command([git, 'rev-parse', '--show-toplevel'])!.trim_space()
	commit := command([git, 'rev-parse', 'HEAD'])!.trim_space()
	compiler := os.find_abs_path_of_executable('v')!
	xorriso := os.find_abs_path_of_executable('xorriso')!
	root := os.join_path(state, 'root')
	os.mkdir_all(os.join_path(root, 'boot'))!
	fixture_archive(os.join_path(root, 'boot', 'initramfs.tar.gz'), interpreter, executable,
		library, receipt)!
	iso := os.join_path(state, 'python.iso')
	assembly := command([xorriso, '-as', 'mkisofs', '-o', iso, root])!
	os.write_file(os.join_path(state, 'assembly.log'), assembly)!
	args := [manifest_tool, 'record', iso, architecture, 'iso-preview-2026-12-02', 'preview',
		'https://github.com/vlang/vinix', checkout, commit, checkout + '/third_party/ui2', compiler]
	content := command(args)!
	if content != command(args)! { return error('image inventory changed on repeat capture') }
	layer := json2.decode[Manifest](content)!.image.alpine_python or {
		return error('missing Python receipt in the image manifest')
	}
	mut expected := []apkprovenance.Match{cap: staged.packages.len}
	for entry in staged.packages {
		expected << apkprovenance.Match{
			package: entry.package
			matching_files: entry.matching_files.filter(it != library)
		}
	}
	if layer.receipt_sha256 != staged.receipt_sha256 || layer.packages != expected {
		return error('wrong Python receipt, package inventory or final payload matches')
	}
	manifest := os.join_path(state, 'image.json')
	os.write_file(manifest, content)!
	print(command([manifest_tool, 'verify', iso, manifest])!)
	println('${architecture} Python receipt matched ${interpreter} and excluded the replaced library across ${layer.packages.len} APKs')
}

fn main() {
	if os.args.len != 5 {
		eprintln('Usage: iso-python-provenance IMAGE_MANIFEST ARCH PYTHON_STAGING NEW_STATE_DIR')
		exit(2)
	}
	qualify(os.args[1], os.args[2], os.args[3], os.args[4]) or {
		eprintln(err)
		exit(1)
	}
}
