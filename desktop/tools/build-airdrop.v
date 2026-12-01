// SPDX-License-Identifier: GPL-2.0-or-later
module main

import os
import rand

fn run(program string, args []string) ! {
	mut process := os.new_process(program)
	defer { process.close() }
	process.set_args(args)
	process.run()
	process.wait()
	if process.code != 0 {
		return error('${program} failed (${process.code})')
	}
}

fn ui2_source(root string) !string {
	explicit := os.getenv('VINIX_UI2_SOURCE')
	candidates := if explicit != '' {
		[explicit]
	} else {
		[root + '/../ui2', root + '/third_party/ui2']
	}
	for candidate in candidates {
		if os.is_file(candidate + '/v.mod') {
			return os.real_path(candidate)
		}
	}
	return error('Set VINIX_UI2_SOURCE to a UI2 checkout.')
}

fn build() ! {
	root := os.real_path(os.join_path(os.dir(@FILE), '../..'))
	source := root + '/desktop/airdrop'
	compiler := os.real_path(@VEXE)
	vroot := os.dir(compiler)
	tls := vroot + '/thirdparty/mbedtls'
	mode := os.args[1] or { 'macos' }
	arch := mode.trim_string_right('-test')
	guest_test := mode.ends_with('-test')
	cross := arch in ['arm64', 'amd64']
	if !cross && mode !in ['macos', 'test'] {
		return error('Usage: build-airdrop.v [macos [output]] | test | <arm64|amd64>[-test] output clang sysroot gcclib')
	}
	if cross && os.args.len != 6 {
		return error('Cross builds require output, clang, sysroot and GCC runtime paths.')
	}
	app := os.abs_path(os.args[2] or { root + '/build/Vinix AirDrop.app' })
	work := os.join_path(os.temp_dir(), 'vinix-airdrop-' + rand.uuid_v4())
	os.mkdir(work)!
	defer { os.rmdir_all(work) or {} }
	modules := work + '/vmodules'
	clang := if cross { os.args[3] } else { os.find_abs_path_of_executable('clang')! }
	triple := if arch == 'arm64' { 'aarch64-linux-musl' } else { 'x86_64-linux-musl' }
	mut cc := ['-O2', '-I' + tls + '/include', '-I' + vroot + '/thirdparty/fontstash']
	mut sysroot := ''
	mut gcclib := ''
	if cross {
		sysroot = os.args[4]
		gcclib = os.args[5]
		cc << ['--target=' + triple, '-nostdinc', '-isystem', gcclib + '/include', '-isystem',
			sysroot + '/usr/include', '-D_GNU_SOURCE', '-U__ARM_NEON', '-fno-stack-protector',
			'-w']
	}
	mut objects := []string{}
	for name in ['chacha20', 'poly1305', 'chachapoly', 'platform_util', 'constant_time'] {
		object := work + '/' + name + '.o'
		run(clang, [...cc, '-I' + source, '-DMBEDTLS_CONFIG_FILE="mbedtls_config.h"', '-c',
			tls + '/library/' + name + '.c', '-o', object])!
		objects << object
	}
	mut flags := ['-nocache', '-gc', 'none', '-d', 'no_backtrace', '-d', 'no_segfault_handler',
		'-path', '@vlib|' + modules + '|' + root + '|@vmodules']
	if mode == 'test' {
		run(compiler, [...flags, '-cc', clang, '-ldflags', objects.join(' '), 'test', source])!
		return
	}
	client := source + '/client'
	if cross {
		generated := work + '/airdrop.c'
		flags << ['-os', 'linux', '-arch', arch, '-o', generated]
		mut runtime := [vroot + '/vlib/os/execute_capture_nix.c']
		if guest_test {
			run(compiler, [...flags, '-stats', source + '/transfer_test.v'])!
		} else {
			os.mkdir_all(modules)!
			run(root + '/desktop/tools/stage_ui2',
				[modules + '/ui2', ui2_source(root)!, root + '/desktop/tools/ui2_vinix_backend.v'])!
			run(compiler, [...flags, '-prod', '-d', 'ui2_headless', '-d', 'vinix_airdrop', client])!
			runtime << vroot + '/vlib/fontstash/fontstash_impl.c'
		}
		binary := work + '/vinix-airdrop'
		run(clang, [...cc, '-static', '-nostdlib', sysroot + '/usr/lib/crt1.o',
			sysroot + '/usr/lib/crti.o', gcclib + '/crtbeginT.o', generated, ...runtime, ...objects,
			'-L' + sysroot + '/usr/lib', '-L' + gcclib, '-lgcc_eh', '-lc', '-lgcc', '-lm', '-lpthread',
			gcclib + '/crtend.o', sysroot + '/usr/lib/crtn.o', '-fuse-ld=lld', '-o', binary])!
		os.mkdir_all(os.dir(app))!
		os.cp(binary, app)!
		os.chmod(app, 0o755)!
		return
	}
	$if macos {
		os.mkdir_all(modules)!
		os.symlink(ui2_source(root)!, modules + '/ui2')!
		os.setenv('V_MACOS_V3_NO_FALLBACK', '1', true)
		os.mkdir_all(app + '/Contents/MacOS')!
		os.cp(source + '/client/Info.plist', app + '/Contents/Info.plist')!
		run(compiler, [...flags, '-prod', '-cc', clang, '-ldflags', objects.join(' '), '-o',
			app + '/Contents/MacOS/vinix-airdrop', client])!
		run('/usr/bin/codesign', ['--force', '--sign', '-', app])!
		println(app)
	} $else {
		return error('Build the macOS client on a Mac.')
	}
}

fn main() {
	build() or {
		eprintln(err.msg())
		exit(1)
	}
}
