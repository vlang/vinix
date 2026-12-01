// SPDX-License-Identifier: GPL-2.0-or-later
module main

import crypto.sha256
import os

const dependency_repos = ['freestnd-c-hdrs', 'cc-runtime', 'c/flanterm', 'uacpi-repository',
	'lwip-repository']

// These are the tracked inputs of the production kernel-only entry points.
const source_paths = ['kernel', 'scripts/build-amd64.sh', 'scripts/build-aarch64.sh',
	'build-support/find-v.sh', 'build-support/run-v-tool.sh', 'build-support/kernel-reproducibility',
	'build-support/cachecli', 'build-support/cachekey', 'tests/native-generators',
	'tests/linuxkpi/hosttest', 'tools/sourcecommand', 'tools/packages/imageinputs',
	'tools/prune-build-artifacts', 'tools/prune-build-artifacts.v', 'tools/prunehost', 'tools/hosttest']

fn checked(argv []string, env map[string]string, cwd string, log string) !string {
	mut proc := os.new_process(os.find_abs_path_of_executable(argv[0])!)
	defer { proc.close() }
	proc.set_args(argv[1..])
	proc.set_environment(env)
	proc.set_work_folder(cwd)
	proc.set_redirect_stdio_merged()
	proc.run()
	output := proc.stdout_slurp()
	proc.wait()
	os.write_file(log, '${argv.map(os.quoted_path(it)).join(' ')}\n${output}')!
	if proc.code != 0 {
		return error('${argv[0]} exited ${proc.code}. See ${log}')
	}
	return output.trim_space()
}

fn digest(path string) !string {
	return sha256.sum(os.read_bytes(path)!).hex()
}

fn vlib_inventory(v string) !string {
	root := '${os.dir(v)}/vlib'
	mut files := os.walk_ext(root, '', hidden: true)
	if files.len == 0 {
		return error('Cannot locate V library sources beside ${v}')
	}
	files.sort()
	mut entries := []string{cap: files.len}
	for path in files {
		if os.is_file(path) {
			entries << '${digest(path)!} ${path[root.len + 1..]}'
		}
	}
	return entries.join_lines() + '\n'
}

fn prepare(side string, archive string, cache string, env map[string]string, mtime i64) ! {
	os.mkdir(side)!
	checked(['tar', '-xf', archive], env, side, '${side}/extract.log')!
	kernel := '${side}/kernel'
	if cache != '' {
		for index, dep in dependency_repos {
			checked(['git', 'clone', '--quiet', '--no-hardlinks', '${cache}/${dep}', dep],
				env, kernel, '${side}/cache-${index}.log')!
		}
		os.cp('${cache}/c/nanoprintf_orig.h', '${kernel}/c/nanoprintf_orig.h')!
	}
	checked(['${kernel}/get-deps'], env, kernel, '${side}/dependencies.log')!
	mut inputs := []string{}
	for index, dep in dependency_repos {
		head := checked(['git', '-C', dep, 'rev-parse', 'HEAD'], env, kernel,
			'${side}/dependency-${index}.log')!
		inputs << '${dep} ${head}'
	}
	for dep in ['c/nanoprintf_orig.h', 'c/nanoprintf.h'] {
		inputs << '${dep} ${digest('${kernel}/${dep}')!}'
	}
	os.write_file('${side}/inputs.txt', inputs.join_lines() + '\n')!
	os.utime('${kernel}/main.v', mtime, mtime)!
}

fn build(side string, arch string, options map[string]string) ![]u8 {
	temp := '${side}/tmp-${arch}'
	os.mkdir(temp)!
	output := '${side}/release-${arch}'
	mut env := options.clone()
	env['TMPDIR'] = temp
	env['VTMP'] = temp
	env['VCACHE'] = '${temp}/cache'
	env['VINIX_${arch.to_upper()}_BUILD_DIR'] = output
	checked(['${side}/scripts/build-${arch}.sh', '--no-userland', '--no-iso'], env, side,
		'${side}/${arch}.log')!
	kernel := os.read_bytes('${output}/bin/vinix')!
	machine := if arch == 'amd64' { u8(62) } else { u8(183) }
	if kernel.len < 64 || kernel[..6] != [u8(0x7f), `E`, `L`, `F`, 2, 1]
		|| kernel[16..20] != [u8(2), 0, machine, 0] {
		return error('${arch} build did not produce the expected executable ELF')
	}
	elf := kernel.bytestr()
	if !elf.contains('.debug_info') || !elf.contains('/usr/src/vinix/kernel') || elf.contains(side) {
		return error('${arch} debug information is missing or contains its private build path')
	}
	return kernel
}

fn verify(state string, repo string, revision string, cache string) ! {
	os.mkdir(state)!
	mut env := os.environ()
	// Release entry points select their production defaults. The fixture sets
	// the two variation parameters explicitly below.
	for key in ['PROD', 'VFLAGS', 'CFLAGS', 'CPPFLAGS', 'LDFLAGS', 'MAKEFLAGS', 'MFLAGS',
		'MAKEOVERRIDES', 'KERNEL_LINK_RANDOMIZE', 'KERNEL_LINK_SEED', 'LINUXKPI', 'ALLOC_TRACK',
		'PCI_CONFIG_TEST', 'PCI_TOPOLOGY_TEST', 'ACPI_SYNC_TEST', 'STACK_GUARD_TEST', 'VINIX_LLVM_AR',
		'VINIX_LD_X86_64', 'VINIX_LD_AARCH64', 'LIMINE_MP', 'VROOT'] {
		env.delete(key)
	}
	env['LC_ALL'] = 'C'
	env['VINIX_PRUNE_BUILD'] = '0'
	commit := checked(['git', 'rev-parse', '--verify', '${revision}^{commit}'], env, repo,
		'${state}/revision.log')!
	epoch := checked(['git', 'show', '-s', '--format=%ct', commit], env, repo, '${state}/epoch.log')!
	env['SOURCE_DATE_EPOCH'] = epoch
	v := os.real_path(os.find_abs_path_of_executable(os.getenv_opt('V') or { 'v' })!)
	env['V'] = v
	mut tools := []string{}
	for executable in [v, 'clang', 'ld.lld', 'llvm-ar', 'make', 'rsync'] {
		path := os.find_abs_path_of_executable(executable)!
		operation := if path == v { 'version' } else { '--version' }
		checked([path, operation], env, state, '${state}/tool-${os.file_name(path)}.log')!
		tools << '${path} ${digest(path)!}'
	}
	os.write_file('${state}/tools.txt', tools.join_lines() + '\n')!
	vlib := vlib_inventory(v)!
	os.write_file('${state}/vlib-sha256.txt', vlib)!
	archive := '${state}/source.tar'
	mut archive_args := ['git', 'archive', '--output=${archive}', commit]
	archive_args << source_paths
	checked(archive_args, env, repo, '${state}/source.log')!
	os.write_file('${state}/source.txt', '${commit}\n${digest(archive)!}\n${epoch}\n')!
	first_side := '${state}/first'
	second_side := '${state}/independent-second'
	prepare(first_side, archive, cache, env, epoch.i64() + 11)!
	prepare(second_side, archive, cache, env, epoch.i64() + 73)!
	if os.read_file('${first_side}/inputs.txt')! != os.read_file('${second_side}/inputs.txt')! {
		return error('kernel dependency identities differ')
	}
	mut first_env := env.clone()
	first_env['NPROC'] = '4'
	first_env['TZ'] = 'UTC'
	mut second_env := env.clone()
	second_env['NPROC'] = '7'
	second_env['TZ'] = 'GMT+8'
	mut result := ['architecture size first-sha256 second-sha256']
	for arch in ['amd64', 'aarch64'] {
		first := build(first_side, arch, first_env)!
		second := build(second_side, arch, second_env)!
		result << '${arch} ${first.len} ${sha256.sum(first).hex()} ${sha256.sum(second).hex()}'
		os.write_file('${state}/kernels.txt', result.join_lines() + '\n')!
		if first != second {
			return error('${arch} executable bytes differ. See ${state}/kernels.txt')
		}
		println(result.last())
	}
	if vlib != vlib_inventory(v)! {
		return error('The V library sources changed during the builds')
	}
}

fn main() {
	if os.args.len !in [4, 5] {
		eprintln('Usage: kernel-reproducibility NEW_STATE REPOSITORY REVISION [CACHED_KERNEL_DEPS]')
		exit(2)
	}
	cache := if os.args.len == 5 { os.real_path(os.args[4]) } else { '' }
	verify(os.abs_path(os.args[1]), os.real_path(os.args[2]), os.args[3], cache) or {
		eprintln(err)
		exit(1)
	}
}
