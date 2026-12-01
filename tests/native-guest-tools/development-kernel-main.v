// SPDX-License-Identifier: GPL-2.0-or-later
module main

import crypto.sha256
import fixturehost
import guesthost
import json2
import os
import policyhost
import tools.development.devcore

const kernel_artifact = 'kernel/bin/vinix'

struct SourceProof {
	schema          int
	architecture    string
	source_revision string
	source_sha256   string
}

struct QualificationProof {
	source_revision         string
	source_sha256           string
	bootstrap_kernel_sha256 string
	vinix_build_sha256      string
	fixture_sha256          string
	booted_kernel_sha256    map[string]string
	reproducible            bool
}

fn command(argv []string) ! {
	fixturehost.inherited_command_environment_preferred(argv, policyhost.environment(),
		policyhost.caller_arch())!
}

fn copy_sdk(source string, destination string) ! {
	os.mkdir_all(destination)!
	command(['rsync', '-a', '--exclude=*.py', '--exclude=*.pyc', '--exclude=*.pyo', source + '/',
		destination + '/'])!
}

fn check_elf(path string) ! {
	mut file := os.open(path)!
	defer { file.close() }
	mut header := []u8{len: 20}
	if file.read(mut header)! != header.len || header[..6] != [u8(0x7f), `E`, `L`, `F`, 2, 1]
		|| header[18..20] != [u8(183), 0] {
		return error('expected ARM64 ELF at ' + path)
	}
}

fn retain(debugfs string, disk string, name string, destination string) ! {
	// debugfs has its own argv parser for -R.
	path := os.join_path(destination, name)
	if path.contains('"') || path.contains('\\') || path.contains('\n') {
		return error('unsupported evidence path')
	}
	command([debugfs, '-R', 'dump /' + name + ' "' + path + '"', disk])!
	if os.file_size(path) == 0 { return error('missing guest evidence ' + name) }
}

fn verify(state string, source SourceProof) !map[string]string {
	text := os.read_file(state + '/kernel-plan.json')!
	plan := json2.decode[devcore.BuildPlan](text, strict: true)!
	if plan.source != devcore.Pin{'/source', source.source_sha256} || plan.steps.len != 1
		|| plan.steps[0].name != 'kernel' || plan.steps[0].directory != 'kernel'
		|| plan.steps[0].artifacts != [kernel_artifact] || plan.epoch != 1700000000 {
		return error('unexpected native kernel plan')
	}
	for _, pin in plan.tools {
		devcore.verify(devcore.Pin{state + '/rootfs' + pin.path, pin.sha256})!
	}
	for pin in plan.inputs {
		devcore.verify(devcore.Pin{state + '/rootfs' + pin.path, pin.sha256})!
	}
	mut hashes := map[string]string{}
	for output in ['a', 'b'] {
		kernel := state + '/vinix-' + output
		check_elf(kernel)!
		artifact := devcore.file_hash(kernel)!
		receipt := json2.decode[devcore.BuildReceipt](os.read_file(state + '/' + output + '.json')!,
			strict: true
		)!
		if receipt.uid != 1000 || receipt.kernel != 'Vinix' || !receipt.complete || receipt.epoch != plan.epoch
			|| receipt.plan_sha256 != sha256.sum(text.bytes()).hex() || receipt.source != plan.source
			|| receipt.tools != plan.tools || receipt.inputs != plan.inputs || receipt.steps.len != 1
			|| receipt.steps[0].name != 'kernel' || receipt.steps[0].exit_code != 0
			|| receipt.steps[0].artifacts[kernel_artifact] != artifact {
			return error('native kernel output does not match its receipt: ' + output)
		}
		hashes[output] = artifact
	}
	return hashes
}

fn boot_kernel(state string, output string, artifact string, init string, fails []string) ! {
	reboot := state + '/reboot-' + output
	os.mkdir_all(reboot + '/output/bin')!
	os.mkdir_all(reboot + '/rootfs')!
	os.write_file(reboot + '/rootfs/reboot-only', '')!
	os.cp(state + '/vinix-' + output, reboot + '/output/bin/vinix')!
	if devcore.file_hash(reboot + '/output/bin/vinix')! != artifact {
		return error('kernel changed before reboot: ' + output)
	}
	next_archive := guesthost.image(init, reboot)!
	next := guesthost.launch(init, next_archive, reboot, reboot + '/output', 'aarch64', true)!
	os.write_file(reboot + '/qemu-reboot.json', json2.encode(next.command) + '\n')!
	if guesthost.boot(next.command, next.env, reboot, ['KERNEL SELFHOST REBOOT PASS'], fails, 120, true)! != 0 {
		return error('natively rebuilt kernel did not boot: ' + output)
	}
}

fn qualify(args []string) ! {
	if args.len != 7 {
		return error('Usage: development-kernel-main BOOT-KERNEL SOURCE-STAGE ALPINE-SDK V-ROOT BUSYBOX VINIX-BUILD NEW-STATE')
	}
	for path in [args[0], args[3] + '/v', args[4], args[5]] { check_elf(path)! }
	source := json2.decode[SourceProof](os.read_file(args[1] + '/kernel-source.json')!)!
	if source.schema != 1 || source.architecture != 'aarch64'
		|| os.read_file(args[1] + '/source/SOURCE_REVISION')!.trim_space() != source.source_revision
		|| devcore.tree_hash(args[1] + '/source')! != source.source_sha256 {
		return error('kernel source staging receipt does not match its contents')
	}
	state := os.abs_path(args[6])
	devcore.fresh_directory(state)!
	root := state + '/rootfs'
	copy_sdk(args[2], root)!
	copy_sdk(args[3], root + '/usr/lib/vlang')!
	devcore.copy_tree(args[1] + '/source', root + '/source')!
	os.write_file(root + '/source.sha256', source.source_sha256 + '\n')!
	for path in ['bin', 'usr/bin', 'tmp'] { os.mkdir_all(root + '/' + path)! }
	os.cp(args[4], root + '/bin/busybox')!
	os.cp(args[5], root + '/usr/bin/vinix-build')!
	for name in ['sh', 'find', 'sort', 'grep', 'uname', 'mkdir', 'rm', 'ln', 'dirname', 'cp', 'sed',
		'mv', 'touch', 'ls'] {
		os.symlink('busybox', root + '/bin/' + name)!
	}
	os.mkdir_all(state + '/bootstrap/bin')!
	os.cp(args[0], state + '/bootstrap/bin/vinix')!
	bootstrap := devcore.file_hash(state + '/bootstrap/bin/vinix')!
	tool := devcore.file_hash(root + '/usr/bin/vinix-build')!
	cc := os.getenv_opt('CC_AARCH64') or { 'aarch64-linux-musl-gcc' }
	fixture := state + '/fixture.o'
	guesthost.compile_module(guesthost.root() + '/tests/development/kernelguest', fixture, 'aarch64',
		[cc, '-Wall', '-Wextra', '-Werror', '-O2'])!
	init := state + '/init'
	command([cc, '-static', '-o', init, fixture])!
	archive := guesthost.image(init, state)!
	launch := guesthost.launch(init, archive, state, state + '/bootstrap', 'aarch64', true)!
	mut argv := guesthost.arm_home_launch(launch.command, state, guesthost.root())!
	argv[argv.index('-m') + 1] = '8192'
	os.write_file(state + '/qemu-build.json', json2.encode(argv) + '\n')!
	fails := ['KERNEL SELFHOST FAIL', 'KERNEL PANIC']
	debugfs := os.getenv_opt('VINIX_DEBUGFS') or { os.find_abs_path_of_executable('debugfs')! }
	result := guesthost.boot(argv, launch.env, state, ['KERNEL SELFHOST PASS'], fails, 7200, true)!
	if result != 0 {
		for name in ['kernel-plan.json', 'a.json', 'a.log', 'b.json', 'b.log'] {
			retain(debugfs, state + '/root.ext2', name, state) or { eprintln(err) }
		}
		return error('native kernel build failed')
	}
	for name in ['kernel-plan.json', 'a.json', 'a.log', 'b.json', 'b.log', 'vinix-a', 'vinix-b'] {
		retain(debugfs, state + '/root.ext2', name, state)!
	}
	hashes := verify(state, source)!
	for output in ['a', 'b'] {
		boot_kernel(state, output, hashes[output], init, fails)!
	}
	proof := QualificationProof{
		source_revision:         source.source_revision
		source_sha256:           source.source_sha256
		bootstrap_kernel_sha256: bootstrap
		vinix_build_sha256:      tool
		fixture_sha256:          devcore.file_hash(init)!
		booted_kernel_sha256:    hashes
		reproducible:            hashes['a'] == hashes['b']
	}
	os.write_file(state + '/qualification.json', json2.encode(proof, prettify: true) + '\n')!
	if !proof.reproducible { return error('native kernel builds did not produce identical ELFs') }
}

fn main() {
	qualify(os.args[1..]) or {
		eprintln(err)
		exit(1)
	}
}
