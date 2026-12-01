// SPDX-License-Identifier: GPL-2.0-or-later
module devcore

import os

const kernel_path = '/usr/bin:/bin'
pub const x86_kernel_step_timeout = 7200

pub fn kernel_arch_option(args []string) !(string, []string) {
	if args.len == 0 || args[0] != '--arch' { return 'aarch64', args }
	if args.len < 2 || args[1] !in ['aarch64', 'x86_64'] {
		return error('--arch requires aarch64 or x86_64')
	}
	return args[1], args[2..]
}

fn kernel_command(name string) !Pin {
	for directory in kernel_path.split(':') {
		path := directory + '/' + name
		if os.is_file(path) && os.is_executable(path) {
			return Pin{path, file_hash(path)!}
		}
	}
	return error('native kernel build requires ' + name + ' in ' + kernel_path)
}

// Make builds a new copy of the standard production target. Keep its command
// search path fixed and pin the executable inputs to the recipe.
pub fn kernel_plan(architecture string, source Pin, v_root string, sdk_paths []string) !BuildPlan {
	if architecture !in ['aarch64', 'x86_64'] {
		return error('unsupported native kernel architecture: ' + architecture)
	}
	if sdk_paths.len == 0 {
		return error('supply native SDK paths for compiler subprograms and runtime')
	}
	if !v_root.starts_with('/') || v_root.bytes().any(!it.is_alnum() && it !in [`/`, `-`, `_`,
		`.`])
		|| !os.is_dir(v_root + '/vlib') {
		return error('provide an absolute native V installation path usable by make')
	}
	mut inputs := [Pin{v_root, tree_hash(v_root)!}]
	for path in sdk_paths {
		if !path.starts_with('/') { return error('SDK input path must be absolute: ' + path) }
		inputs << Pin{path, if os.is_dir(path) { tree_hash(path)! } else { file_hash(path)! }}
	}
	v := v_root + '/v'
	mut tools := {
		'v':  Pin{v, file_hash(v)!}
		'sh': Pin{'/bin/sh', file_hash('/bin/sh')!}
	}
	for command in ['make', 'gcc', 'ar', 'as', 'ld', 'find', 'sort', 'grep', 'uname', 'mkdir',
		'rm', 'ln', 'dirname', 'cp', 'sed', 'mv', 'touch', 'ls'] {
		tools[command] = kernel_command(command)!
	}
	mut env := {
		'PATH':                          kernel_path
		'VJOBS':                         '1'
		'V_C_ERROR_BUG_REPORT_DISABLED': '1'
	}
	mut steps := []BuildStep{}
	if architecture == 'x86_64' {
		// The production recipe compiles this generated C into the x86 kernel.
		// Run the same generator with the native SDK and V's no-GC runtime.
		env['V'] = '{v}'
		tools['readlink'] = kernel_command('readlink')!
		for name in ['Scrt1.o', 'crt1.o', 'crti.o', 'crtn.o', 'libc.so', 'libm.a', 'libdl.a',
			'libpthread.a', 'libutil.a', 'libssp_nonshared.a', 'libgcc_s.so', 'libgcc_s.so.1'] {
			path := '/usr/lib/' + name
			inputs << Pin{path, file_hash(path)!}
		}
		steps << BuildStep{
			name: 'sampler-build'
			directory: 'tests/native-generators'
			argv: ['{v}', '-cc', '{gcc}', '-gc', 'none', '-nocache', '-enable-globals', '-showcc',
				'-d', 'no_backtrace', '-d', 'no_segfault_handler',
				'-path', '@vlib|{work}|{work}/tests/native-generators', '-o', 'kernel-sampler', 'main.v']
			artifacts: ['tests/native-generators/kernel-sampler']
		}
		steps << BuildStep{
			name: 'sampler-directory'
			directory: 'kernel'
			argv: ['{mkdir}', '-p', 'obj']
		}
		steps << BuildStep{
			name: 'sampler-source'
			directory: 'kernel'
			argv: ['{work}/tests/native-generators/kernel-sampler', 'sampler', '{work}/kernel/obj/heap_benchmark.c']
			artifacts: ['kernel/obj/heap_benchmark.c']
		}
	}
	linker := if architecture == 'aarch64' { 'LD_AARCH64={ld}' } else { 'LD_X86_64={ld}' }
	steps << BuildStep{
		name:      'kernel'
		directory: 'kernel'
		argv:      ['{make}', 'ARCH=' + architecture, 'SHELL={sh}', 'V={v}', 'CC={gcc}', 'AR={ar}',
			linker, 'KERNEL_LINK_RANDOMIZE=0', 'VFLAGS=-no-parallel -no-memory-limit',
			'CFLAGS=-O2 -fno-var-tracking -ffile-prefix-map={work}=.']
		artifacts: ['kernel/bin/vinix']
	}
	plan := BuildPlan{
		source: source
		inputs: inputs
		tools: tools
		epoch: 1700000000
		timeout_seconds: if architecture == 'x86_64' { x86_kernel_step_timeout } else { 3600 }
		environment: env
		steps: steps
	}
	validate_plan(plan)!
	return plan
}
