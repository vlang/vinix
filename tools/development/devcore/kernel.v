// SPDX-License-Identifier: GPL-2.0-or-later
module devcore

import os

const kernel_path = '/usr/bin:/bin'

fn kernel_command(name string) !Pin {
	for directory in kernel_path.split(':') {
		path := directory + '/' + name
		if os.is_file(path) && os.is_executable(path) {
			return Pin{path, file_hash(path)!}
		}
	}
	return error('native kernel build requires ' + name + ' in ' + kernel_path)
}

// Make builds a new copy of the standard production ARM64 target. Keep its
// command search path fixed and pin every external command its recipe runs.
pub fn arm64_kernel_plan(source Pin, v_root string, sdk_paths []string) !BuildPlan {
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
	plan := BuildPlan{
		source:      source
		inputs:      inputs
		tools:       tools
		epoch:       1700000000
		environment: {
			'PATH':                          kernel_path
			'VJOBS':                         '1'
			'V_C_ERROR_BUG_REPORT_DISABLED': '1'
		}
		steps:       [BuildStep{
			name:      'kernel'
			directory: 'kernel'
			argv:      ['{make}', 'ARCH=aarch64', 'SHELL={sh}', 'V={v}', 'CC={gcc}', 'AR={ar}',
				'LD_AARCH64={ld}', 'KERNEL_LINK_RANDOMIZE=0', 'VFLAGS=-no-parallel -no-memory-limit',
				'CFLAGS=-O2 -fno-var-tracking -ffile-prefix-map={work}=.']
			artifacts: ['kernel/bin/vinix']
		}]
	}
	validate_plan(plan)!
	return plan
}
