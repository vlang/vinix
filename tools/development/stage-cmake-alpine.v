// SPDX-License-Identifier: GPL-2.0-or-later
// Prepare the Alpine compiler prefix for native development gates.
module main

import devcore
import os

const version = '14.2.0'

fn copy_input(overlay string, source string, destination string) ! {
	if !os.real_path(source).starts_with(overlay + '/') {
		return error('input escapes the Alpine overlay: ' + source)
	}
	devcore.copy_tree(source, destination)!
}

fn build_driver(base string, name string, arch string) ! {
	v := os.find_abs_path_of_executable(os.getenv_opt('VINIX_V_COMPILER') or { @VEXE })!
	cc := os.find_abs_path_of_executable('${arch}-linux-musl-gcc')!
	work := base + '/.build'
	os.mkdir(work, mode: 0o700)!
	generated := work + '/cc.c'
	repository := os.dir(os.dir(os.dir(@FILE)))
	env := devcore.environment(0)
	defines := if name == 'c++' { ['-d', 'vinix_cxx'] } else { []string{} }
	v_arch := if arch == 'aarch64' { 'arm64' } else { 'amd64' }
	status := devcore.run([v, '-nocache', '-gc', 'none', '-d', 'no_backtrace', '-d',
		'no_segfault_handler', ...defines, '-os', 'linux', '-arch', v_arch, '-o', generated,
		repository + '/tools/development/cmakecc/main.v'], repository, env, 120, work + '/v.log')!
	if status != 0 {
		return error('${name} launcher translation failed; see ${work}/v.log')
	}
	mut sources := [generated]
	runtime := os.dir(os.real_path(v)) + '/vlib/os/execute_capture_nix.c'
	if os.is_file(runtime) {
		sources << runtime
	}
	binary := base + '/bin/' + name
	if devcore.run([cc, '-static', '-O2', '-std=gnu11', '-D_GNU_SOURCE', ...sources, '-o', binary,
		'-lm', '-lpthread'], repository, env, 120, work + '/link.log')! != 0 {
		return error('${name} launcher link failed; see ${work}/link.log')
	}
	os.chmod(binary, 0o755)!
	os.rmdir_all(work)!
}

fn stage(overlay string, target string, arch string, cxx bool) ! {
	if !os.is_dir(overlay) || os.is_link(overlay) {
		return error('Alpine overlay must be an ordinary directory')
	}
	source := os.real_path(overlay)
	absolute := os.abs_path(target)
	base := os.real_path(os.dir(absolute)) + '/' + os.base(absolute)
	if base == source || base.starts_with(source + '/') {
		return error('stage outside the Alpine overlay')
	}

	triplet := '${arch}-alpine-linux-musl'
	gcc_libexec := 'libexec/gcc/${triplet}/${version}'
	musl_loader := 'ld-musl-${arch}.so.1'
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
	for alias in [musl_loader, 'libc.musl-${arch}.so.1'] {
		os.symlink('libc.so', '${base}/lib/${alias}')!
	}

	build_driver(base, 'cc', arch)!
	if cxx {
		copy_input(source, '${source}/usr/bin/g++', '${base}/bin/g++')!
		copy_input(source, '${source}/usr/${gcc_libexec}/cc1plus', '${base}/${gcc_libexec}/cc1plus')!
		if !os.is_file('${base}/include/c++/${version}/iostream') || !os.is_file('${base}/lib/libstdc++.so') {
			return error('C++ mode requires the matching libstdc++ development package')
		}
		build_driver(base, 'c++', arch)!
	}
	os.chmod(base, 0o755)!
	println('Prepared Alpine compiler prefix SHA-256 ${devcore.tree_hash(base)!}')
}

fn main() {
	if os.args.len == 2 && os.args[1] == '--help' {
		println('Usage: v run stage-cmake-alpine.v [--arch aarch64|x86_64] ALPINE-GCC-14.2-OVERLAY FRESH-PREFIX [--cxx]')
		return
	}
	mut arch := 'x86_64'
	mut first := 1
	if os.args.len > 1 && os.args[1] == '--arch' {
		if os.args.len < 3 || os.args[2] !in ['aarch64', 'x86_64'] {
			eprintln('--arch requires aarch64 or x86_64')
			exit(2)
		}
		arch = os.args[2]
		first = 3
	}
	args := os.args[first..]
	cxx := args.len == 3 && args[2] == '--cxx'
	if args.len != 2 && !cxx {
		eprintln('Expected the Alpine overlay, a fresh output prefix and optional --cxx. See --help.')
		exit(2)
	}
	stage(args[0], args[1], arch, cxx) or {
		eprintln(err)
		exit(1)
	}
}
