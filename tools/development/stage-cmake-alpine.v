// SPDX-License-Identifier: GPL-2.0-or-later
// Prepare the Alpine x86-64 compiler prefix for the CMake and Ninja gate.
module main

import devcore
import os

const triplet = 'x86_64-alpine-linux-musl'
const version = '14.2.0'
const gcc_libexec = 'libexec/gcc/${triplet}/${version}'
const musl_loader = 'ld-musl-x86_64.so.1'

fn copy_input(overlay string, source string, destination string) ! {
	if !os.real_path(source).starts_with(overlay + '/') {
		return error('input escapes the Alpine overlay: ' + source)
	}
	devcore.copy_tree(source, destination)!
}

fn build_cc(base string) ! {
	v := os.find_abs_path_of_executable(os.getenv_opt('VINIX_V_COMPILER') or { @VEXE })!
	cc := os.find_abs_path_of_executable('x86_64-linux-musl-gcc')!
	work := base + '/.build'
	os.mkdir(work, mode: 0o700)!
	generated := work + '/cc.c'
	repository := os.dir(os.dir(os.dir(@FILE)))
	env := devcore.environment(0)
	status := devcore.run([v, '-nocache', '-gc', 'none', '-d', 'no_backtrace', '-d',
		'no_segfault_handler', '-os', 'linux', '-arch', 'amd64', '-o', generated,
		repository + '/tools/development/cmakecc/main.v'], repository, env, 120, work + '/v.log')!
	if status != 0 {
		return error('cc launcher translation failed; see ${work}/v.log')
	}
	mut sources := [generated]
	runtime := os.dir(os.real_path(v)) + '/vlib/os/execute_capture_nix.c'
	if os.is_file(runtime) {
		sources << runtime
	}
	binary := base + '/bin/cc'
	if devcore.run([cc, '-static', '-O2', '-std=gnu11', '-D_GNU_SOURCE', ...sources, '-o', binary,
		'-lm', '-lpthread'], repository, env, 120, work + '/link.log')! != 0 {
		return error('cc launcher link failed; see ${work}/link.log')
	}
	os.chmod(binary, 0o755)!
	os.rmdir_all(work)!
}

fn stage(overlay string, target string) ! {
	if !os.is_dir(overlay) || os.is_link(overlay) {
		return error('Alpine overlay must be an ordinary directory')
	}
	source := os.real_path(overlay)
	absolute := os.abs_path(target)
	base := os.real_path(os.dir(absolute)) + '/' + os.base(absolute)
	if base == source || base.starts_with(source + '/') {
		return error('stage outside the Alpine overlay')
	}

	devcore.fresh_directory(base)!
	for dir in ['bin', 'lib', 'libexec', 'libexec/gcc', 'libexec/gcc/${triplet}', gcc_libexec,
		triplet] {
		os.mkdir(base + '/' + dir)!
		os.chmod(base + '/' + dir, 0o755)!
	}
	for tool in ['gcc', 'as', 'ld', 'ld.bfd', 'ar', 'ranlib', 'nm', 'strip', 'objcopy', 'objdump',
		'readelf'] {
		copy_input(source, '${source}/usr/bin/${tool}', '${base}/bin/${tool}')!
	}
	copy_input(source, '${source}/bin/busybox', '${base}/bin/busybox')!
	copy_input(source, '${source}/usr/lib/ninja-build/bin/ninja', '${base}/bin/ninja')!
	os.symlink('busybox', '${base}/bin/sh')!
	for program in ['cc1', 'collect2', 'liblto_plugin.so'] {
		copy_input(source, '${source}/usr/${gcc_libexec}/${program}', '${base}/${gcc_libexec}/${program}')!
	}
	for dir in ['include', 'lib/gcc', '${triplet}/bin'] {
		copy_input(source, '${source}/usr/${dir}', '${base}/${dir}')!
	}
	for name in os.ls('${source}/usr/lib')! {
		input := '${source}/usr/lib/${name}'
		if name != 'libc.so' && os.lstat(input)!.get_filetype() != .directory {
			copy_input(source, input, '${base}/lib/${name}')!
		}
	}
	copy_input(source, '${source}/lib/${musl_loader}', '${base}/lib/libc.so')!
	for alias in [musl_loader, 'libc.musl-x86_64.so.1'] {
		os.symlink('libc.so', '${base}/lib/${alias}')!
	}

	build_cc(base)!
	os.chmod(base, 0o755)!
	println('Prepared Alpine compiler prefix SHA-256 ${devcore.tree_hash(base)!}')
}

fn main() {
	if os.args.len == 2 && os.args[1] == '--help' {
		println('Usage: v run stage-cmake-alpine.v ALPINE-X86-64-GCC-14.2-OVERLAY FRESH-PREFIX')
		return
	}
	if os.args.len != 3 {
		eprintln('Expected the Alpine overlay and a fresh output prefix. See --help.')
		exit(2)
	}
	stage(os.args[1], os.args[2]) or {
		eprintln(err)
		exit(1)
	}
}
