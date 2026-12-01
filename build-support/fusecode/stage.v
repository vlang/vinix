// SPDX-License-Identifier: GPL-2.0-or-later
module main

import cachekey
import os

fn main() {
	if os.args.len !in [3, 4] || os.args[1] !in ['x86_64', 'aarch64'] {
		eprintln('usage: stage.v x86_64|aarch64 STAGING [INITRAMFS]')
		exit(2)
	}
	archive := if os.args.len == 4 { os.abs_path(os.args[3]) } else { '' }
	stage(os.args[1], os.abs_path(os.args[2]), archive) or {
		eprintln('FuseCode: ${err}')
		exit(1)
	}
}

fn stage(arch string, staging string, archive string) ! {
	// Desktop builders stage FuseCode before writing their own initramfs. ISO
	// assembly also accepts a base userland archive without desktop apps.
	if archive != '' && os.exec(['tar', '-tf', archive, './usr/bin/fusecode',
		'./usr/share/licenses/fusecode/LICENSE']).exit_code == 0 {
		return
	}
	source := os.join_path(os.dir(@FILE), 'source')
	v := os.getenv_opt('V') or { return error('V compiler path is unset') }
	compiler_setting := 'VINIX_MUSL_CC_${arch.to_upper()}'
	compiler := cachekey.shell_words(os.getenv_opt(compiler_setting) or { '${arch}-linux-musl-gcc' })!
	if compiler.len == 0 {
		return error('${compiler_setting} must name a musl compiler')
	}
	cc := os.find_abs_path_of_executable(compiler[0]) or {
		return error('install ${compiler[0]} or set ${compiler_setting}')
	}
	target := os.exec_opt([cc, ...compiler[1..], '-dumpmachine'])!.output.trim_space()
	if !target.starts_with('${arch}-') || !target.contains('linux') {
		return error('${compiler[0]} targets ${target}, expected ${arch}-linux')
	}
	bin := os.join_path(staging, 'usr', 'bin')
	licenses := os.join_path(staging, 'usr', 'share', 'licenses', 'fusecode')
	os.mkdir_all(bin)!
	os.mkdir_all(licenses)!
	println('==> Building FuseCode for ${arch}...')
	os.chdir(source)!
	for key in ['VFLAGS', 'CFLAGS', 'CPPFLAGS', 'LDFLAGS'] {
		os.unsetenv(key)
	}
	v_arch := if arch == 'aarch64' { 'arm64' } else { 'amd64' }
	cflags := ['-static', '-s', '-fno-lto', ...compiler[1..].map(os.quoted_path(it))].join(' ')
	executable := os.join_path(bin, 'fusecode')
	license := os.join_path(licenses, 'LICENSE')
	run([v, '-os', 'linux', '-arch', v_arch, '-cc', cc, '-prod', '-enable-globals', '-gc', 'vgc',
		'-cflags', cflags, '-o', executable, 'headless'])!
	os.cp(os.join_path(source, 'LICENSE'), license)!
	// The ISO hashes the archive for legacy disk updates. A rebuild alone
	// should not change its identity through staging timestamps.
	for path in [executable, license, licenses] {
		os.utime(path, 0, 0)!
	}
	if archive != '' {
		os.setenv('COPYFILE_DISABLE', '1', true)
		run(['tar', '--format=ustar', '-rf', archive, '-C', staging, './usr/bin/fusecode',
			'./usr/share/licenses/fusecode'])!
	}
}

fn run(args []string) ! {
	executable := os.find_abs_path_of_executable(args[0])!
	mut process := os.new_process(executable)
	defer { process.close() }
	process.set_args(args[1..])
	process.run()
	process.wait()
	if process.code != 0 {
		return error('${args[0]} exited with status ${process.code}')
	}
}
