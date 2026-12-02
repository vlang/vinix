// SPDX-License-Identifier: GPL-2.0-or-later
module main

import crypto.sha256
import nativedesktopprovenance as native
import os

fn invoke(tool string, args []string, log string, expected_error string) !string {
	mut child := os.new_process(os.find_abs_path_of_executable(tool)!)
	defer { child.close() }
	child.set_args(args)
	child.set_redirect_stdio_merged()
	child.run()
	output := child.stdout_slurp()
	child.wait()
	if log != '' { os.write_file(log, output)! }
	if (expected_error == '' && child.code == 0)
		|| (expected_error != '' && child.code != 0 && output.contains(expected_error)) {
		return output
	}
	return error('${tool} exited ${child.code}: ${output}')
}

fn qualify(state string, manifest_tool string, architecture string, proof string, source []string) ! {
	work := state + '/' + architecture
	os.mkdir(work)!
	staging := work + '/staging'
	iso_tree := work + '/image'
	iso := work + '/vinix-${architecture}.iso'
	defer {
		os.rmdir_all(staging) or {}
		os.rmdir_all(iso_tree) or {}
		os.rm(iso) or {}
	}
	for directory in ['/usr/bin', '/usr/libexec', os.dir(native.receipt_path)] {
		os.mkdir_all(staging + directory)!
	}
	os.mkdir_all(iso_tree + '/boot')!
	for path in native.executable_paths {
		os.link(proof + '/run-1/overlay' + path, staging + path)!
	}
	link := staging + native.boot_link
	os.symlink('../bin/vinix-diagnostics', link)!
	receipt_file := work + '/native-desktop.json'
	receipt_args := ['native-receipt', architecture, proof]
	receipt := invoke(manifest_tool, receipt_args, receipt_file, '')!
	if invoke(manifest_tool, receipt_args, '', '')! != receipt {
		return error('native desktop receipt changed between recordings')
	}
	other_arch := if architecture == 'aarch64' { 'x86_64' } else { 'aarch64' }
	invoke(manifest_tool, ['native-receipt', other_arch, proof], work + '/wrong-architecture.log',
		'expected a native ${other_arch} ELF executable')!
	invoke('install', ['-m644', receipt_file, staging + native.receipt_path], '', '')!
	initramfs := iso_tree + '/boot/initramfs.tar.gz'
	manifest := work + '/manifest.json'
	record_args := ['record', iso, architecture, 'qualification', 'preview', 'vlang/vinix', ...source]
	for changed in [false, true] {
		if changed {
			os.rm(link)!
			os.symlink('../bin/vinix-session', link)!
		}
		invoke('tar', ['--format=ustar', '-czf', initramfs, '-C', staging, '.'], '', '')!
		invoke('xorriso', ['-no_rc', '-as', 'mkisofs', '-R', '-o', iso, iso_tree], '', '')!
		if changed {
			invoke(manifest_tool, record_args, work + '/changed-record.log',
				'native desktop member differs from its qualified overlay')!
			invoke(manifest_tool, ['verify', iso, manifest], work + '/changed-verify.log',
				'native desktop member differs from its qualified overlay')!
		} else {
			inventory := invoke(manifest_tool, record_args, manifest, '')!
			if !inventory.contains('"native_desktop":{"receipt_sha256":"${sha256.hexhash(receipt)}"') {
				return error('image manifest is missing the expected native desktop receipt')
			}
			invoke(manifest_tool, ['verify', iso, manifest], work + '/verify.log', '')!
		}
	}
	println('${architecture} ${sha256.hexhash(receipt)} recorded and verified. Changed links and wrong architecture refused.')
}

fn run(args []string) ! {
	if args.len != 7 {
		return error('usage: MAIN NEW_STATE IMAGE_MANIFEST_TOOL VINIX_REPO UI2_REPO V AMD64_PROOF AARCH64_PROOF')
	}
	state := os.abs_path(args[0])
	os.mkdir(state)!
	repo := os.abs_path(args[2])
	revision := invoke('git', ['-C', repo, 'rev-parse', 'HEAD'], '', '')!.trim_space()
	source := [repo, revision, os.abs_path(args[3]), os.abs_path(args[4])]
	for index, architecture in ['x86_64', 'aarch64']! {
		qualify(state, os.abs_path(args[1]), architecture, os.abs_path(args[index + 5]), source)!
	}
}

fn main() {
	run(os.args[1..]) or {
		eprintln(err)
		exit(1)
	}
}
