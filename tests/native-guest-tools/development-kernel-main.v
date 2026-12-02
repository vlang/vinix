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
const sampler_artifact = 'kernel/obj/heap_benchmark.c'
const sampler_binary = 'tests/native-generators/kernel-sampler'
const usage = 'Usage: development-kernel-main BOOT-KERNEL SOURCE-STAGE ALPINE-SDK V-ROOT BUSYBOX VINIX-BUILD NEW-STATE\n       development-kernel-main --replay SOURCE-RECEIPT ISO-SHA256 PREPARED-STATE'

struct SourceProof {
	schema          int
	architecture    string
	source_revision string
	source_sha256   string
}

struct QualificationProof {
	architecture            string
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

fn check_elf(path string, architecture string) ! {
	mut file := os.open(path)!
	defer { file.close() }
	mut header := []u8{len: 20}
	machine := if architecture == 'aarch64' { u8(183) } else { u8(62) }
	if file.read(mut header)! != header.len || header[..6] != [u8(0x7f), `E`, `L`, `F`, 2, 1]
		|| header[18..20] != [machine, 0] {
		return error('expected ${architecture} ELF at ' + path)
	}
}

fn retain(debugfs string, disk string, name string, destination string) ! {
	// debugfs has its own argv parser for -R.
	path := os.join_path(destination, name)
	if path.contains('"') || path.contains('\\') || path.contains('\n') {
		return error('unsupported evidence path')
	}
	command([debugfs, '-R', 'dump /' + name + ' "' + path + '"', disk])!
	quiet_log := name.ends_with('.sampler-build.log') || name.ends_with('.sampler-source.log')
	if !os.is_file(path) || (os.file_size(path) == 0 && !quiet_log) {
		return error('missing guest evidence ' + name)
	}
}

fn verify(state string, source SourceProof) !map[string]string {
	text := os.read_file(state + '/kernel-plan.json')!
	plan := json2.decode[devcore.BuildPlan](text, strict: true)!
	steps := if source.architecture == 'aarch64' { ['kernel'] } else {
		['sampler-build', 'sampler-directory', 'sampler-source', 'kernel']
	}
	if plan.source != devcore.Pin{'/source', source.source_sha256}
		|| plan.steps.map(it.name) != steps || plan.steps.last().directory != 'kernel'
		|| plan.steps.last().artifacts != [kernel_artifact] || plan.epoch != 1700000000 {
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
		check_elf(kernel, source.architecture)!
		artifact := devcore.file_hash(kernel)!
		receipt := json2.decode[devcore.BuildReceipt](os.read_file(state + '/' + output + '.json')!,
			strict: true
		)!
		if receipt.uid != 1000 || receipt.kernel != 'Vinix' || !receipt.complete || receipt.epoch != plan.epoch
			|| receipt.plan_sha256 != sha256.sum(text.bytes()).hex() || receipt.source != plan.source
			|| receipt.tools != plan.tools || receipt.inputs != plan.inputs
			|| receipt.steps.map(it.name) != steps || receipt.steps.any(it.exit_code != 0)
			|| receipt.steps.last().artifacts[kernel_artifact] != artifact {
			return error('native kernel output does not match its receipt: ' + output)
		}
		if source.architecture == 'x86_64' {
			sampler := state + '/' + output + '.sampler-bin'
			check_elf(sampler, source.architecture)!
			if plan.steps[0].artifacts != [sampler_binary] || plan.steps[2].artifacts != [sampler_artifact]
				|| receipt.steps[0].artifacts[sampler_binary] != devcore.file_hash(sampler)!
				|| receipt.steps[2].artifacts[sampler_artifact] != devcore.file_hash(state + '/' + output + '.sampler.c')! {
				return error('native sampler output does not match its receipt: ' + output)
			}
		}
		hashes[output] = artifact
	}
	return hashes
}

fn boot_kernel(state string, output string, artifact string, init string, architecture string, fails []string) ! {
	reboot := state + '/reboot-' + output
	os.mkdir_all(reboot + '/output/bin')!
	os.mkdir_all(reboot + '/rootfs')!
	os.write_file(reboot + '/rootfs/reboot-only', '')!
	os.cp(state + '/vinix-' + output, reboot + '/output/bin/vinix')!
	if devcore.file_hash(reboot + '/output/bin/vinix')! != artifact {
		return error('kernel changed before reboot: ' + output)
	}
	next_archive := guesthost.image(init, reboot)!
	next := guesthost.launch(init, next_archive, reboot, reboot + '/output', architecture, true)!
	os.write_file(reboot + '/qemu-reboot.json', json2.encode(next.command) + '\n')!
	if guesthost.boot(next.command, next.env, reboot, ['KERNEL SELFHOST REBOOT PASS'], fails, 120, true)! != 0 {
		return error('natively rebuilt kernel did not boot: ' + output)
	}
}

fn checked_source(receipt string, tree string) !SourceProof {
	source := json2.decode[SourceProof](os.read_file(receipt)!)!
	if source.schema != 1 || source.architecture !in ['aarch64', 'x86_64']
		|| os.read_file(tree + '/SOURCE_REVISION')!.trim_space() != source.source_revision
		|| devcore.tree_hash(tree)! != source.source_sha256 {
		return error('kernel source staging receipt does not match its contents')
	}
	return source
}

fn qualify(args []string) ! {
	if args.len != 7 { return error(usage) }
	source := checked_source(args[1] + '/kernel-source.json', args[1] + '/source')!
	architecture := source.architecture
	for path in [args[0], args[3] + '/v', args[4], args[5]] { check_elf(path, architecture)! }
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
		'mv', 'touch', 'ls', 'readlink'] {
		os.symlink('busybox', root + '/bin/' + name)!
	}
	os.mkdir_all(state + '/bootstrap/bin')!
	os.cp(args[0], state + '/bootstrap/bin/vinix')!
	cc := if architecture == 'aarch64' {
		os.getenv_opt('CC_AARCH64') or { 'aarch64-linux-musl-gcc' }
	} else {
		os.getenv_opt('CC_AMD64') or { 'x86_64-linux-musl-gcc' }
	}
	fixture := state + '/fixture.o'
	flags := [cc, '-Wall', '-Wextra', '-Werror', '-O2']
	guesthost.compile_module(guesthost.root() + '/tests/development/kernelguest', fixture, architecture, flags)!
	mut objects := [fixture]
	if architecture == 'x86_64' {
		serial := state + '/serial.o'
		guesthost.compile_module(guesthost.root() + '/tests/kernel-gaps/serialcore', serial, architecture, flags)!
		objects << serial
	}
	init := state + '/init'
	command([cc, '-static', '-o', init, ...objects])!
	archive := guesthost.image(init, state)!
	if architecture == 'x86_64' { os.setenv('VINIX_CMDLINE', 'vinix.disk=auto', true) }
	launch := guesthost.launch(init, archive, state, state + '/bootstrap', architecture, true)!
	build_and_check(state, source, launch, 'qemu-build.json')!
}

fn evidence_names(architecture string) []string {
	mut names := ['kernel-plan.json', 'a.json', 'a.log', 'b.json', 'b.log']
	if architecture == 'x86_64' {
		for label in ['a', 'b'] {
			names << [label + '.sampler-build.log', label + '.sampler-source.log', label + '.sampler-bin', label + '.sampler.c']
		}
	}
	return [...names, 'vinix-a', 'vinix-b']
}

fn replay(args []string) ! {
	if args.len != 4 { return error(usage) }
	state := os.abs_path(args[3])
	if !os.is_dir(state) || os.is_link(state) { return error('prepared state directory is required') }
	source := checked_source(args[1], state + '/rootfs/source')!
	if source.architecture != 'x86_64' { return error('prepared replay requires x86-64 inputs') }
	iso := state + '/test.iso'
	if !os.is_file(iso) || os.is_link(iso) { return error('prepared state requires a regular test.iso') }
	if devcore.file_hash(iso)! != args[2] { return error('prepared build ISO SHA-256 mismatch') }
	for name in ['init', 'bootstrap/bin/vinix', 'rootfs/usr/bin/vinix-build', 'rootfs/usr/lib/vlang/v'] {
		check_elf(state + '/' + name, source.architecture)!
	}
	launch := guesthost.x86_iso_launch(iso, state, true)!
	build_and_check(state, source, launch, 'qemu-replay.json')!
}

fn build_and_check(state string, source SourceProof, launch guesthost.Launch, launch_log string) ! {
	architecture := source.architecture
	owner := state + '/.qualification-owner'
	os.mkdir(owner, mode: 0o700) or { return error('could not reserve qualification state: ' + err.msg()) }
	defer { os.rmdir(owner) or { eprintln(err) } }
	names := evidence_names(architecture)
	for name in ['root.ext2', 'qmp.sock', 'serial.log', launch_log, 'qualification.json',
		'reboot-a', 'reboot-b', ...names] {
		path := state + '/' + name
		if os.exists(path) || os.is_link(path) {
			return error('qualification would overwrite an output: ' + name)
		}
	}
	init := state + '/init'
	bootstrap := devcore.file_hash(state + '/bootstrap/bin/vinix')!
	tool := devcore.file_hash(state + '/rootfs/usr/bin/vinix-build')!
	mut argv := launch.command.clone()
	if architecture == 'aarch64' {
		argv = guesthost.arm_home_launch(argv, state, guesthost.root())!
	} else {
		guesthost.ext2_home_volume(state, 128)!
		argv << ['-drive', 'if=ide,format=raw,file=' + state + '/root.ext2']
		os.unsetenv('VINIX_CMDLINE')
	}
	argv[argv.index('-m') + 1] = if architecture == 'aarch64' { '8192' } else { '12288' }
	os.write_file(state + '/' + launch_log, json2.encode(argv) + '\n')!
	fails := ['KERNEL SELFHOST FAIL', 'KERNEL PANIC']
	debugfs := os.getenv_opt('VINIX_DEBUGFS') or { os.find_abs_path_of_executable('debugfs')! }
	build_timeout := if architecture == 'x86_64' { 2 * devcore.x86_kernel_step_timeout + 1800 } else { 7200 }
	result := guesthost.boot(argv, launch.env, state, ['KERNEL SELFHOST PASS'], fails, build_timeout, true)!
	if result != 0 {
		for name in names {
			retain(debugfs, state + '/root.ext2', name, state) or { eprintln(err) }
		}
		return error('native kernel build failed')
	}
	for name in names {
		retain(debugfs, state + '/root.ext2', name, state)!
	}
	hashes := verify(state, source)!
	for output in ['a', 'b'] {
		boot_kernel(state, output, hashes[output], init, architecture, fails)!
	}
	proof := QualificationProof{
		architecture:            architecture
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

fn dispatch(args []string) ! {
	if args.len > 0 && args[0] == '--replay' {
		replay(args)!
		return
	}
	qualify(args)!
}

fn main() {
	dispatch(os.args[1..]) or {
		eprintln(err)
		exit(1)
	}
}
