// SPDX-License-Identifier: GPL-2.0-or-later
module main

import crypto.sha256
import hwhost
import json2
import os

const fixture_name = 'hosted-x11-diagnostics'

struct Builder {
	host     hwhost.Host
	work     string
	x11      string
	sysroot  string
	userland string
	gcc      string
	llvm     string
}

fn (b Builder) run(args []string) ! {
	hwhost.run_tool(args, {
		'V': b.host.v
	}, b.work + '/build.log', 300)!
}

fn (b Builder) link_static(binary string, sources []string, includes []string) ! {
	lib := b.sysroot + '/usr/lib'
	mut flags := [b.llvm + '/clang', '--target=${b.host.arch}-linux-musl', '-static', '-nostdinc',
		'-nostdlib', '-isystem', b.gcc + '/include', '-isystem', b.sysroot + '/usr/include',
		'-D_GNU_SOURCE', '-O2', '-fno-stack-protector', '-w']
	if b.host.arch == 'aarch64' {
		flags << ['-isystem', b.host.root + '/build-support/aarch64-cc-shim']
	}
	for include in includes { flags << ['-I', include] }
	flags << [lib + '/crt1.o', lib + '/crti.o', b.gcc + '/crtbeginT.o']
	flags << sources
	flags << ['-L' + lib, '-L' + b.gcc, '-lgcc_eh', '-lc', '-lgcc', '-lm', '-lpthread',
		b.gcc + '/crtend.o', lib + '/crtn.o', '-fuse-ld=lld', '-o', binary]
	b.run(flags)!
	b.run([b.llvm + '/llvm-strip', binary])!
}

fn (b Builder) build_desktop_fixture(ui2 string) !string {
	root := b.host.root
	desktop := b.work + '/desktop'
	app := desktop + '/app'
	runtime := b.work + '/v-runtime'
	modules := desktop + '/vmodules'
	os.mkdir_all(desktop)!
	arch := if b.host.arch == 'aarch64' { 'arm64' } else { 'amd64' }
	b.run([root + '/desktop/tools/stage_ui2', modules + '/ui2', ui2,
		root + '/desktop/tools/ui2_headless_bounds.v'])!
	b.run([root + '/desktop/tools/stage_app', app, root + '/desktop', ui2 + '/examples/calculator'])!
	os.cp(root + '/tests/wine-host/diagnostics-fixture.v', app + '/main.v')!
	os.cp(root + '/tests/wine-host/ping-fixture.v', app + '/ping-fixture.v')!
	b.run([root + '/build-support/compile-v-module', root + '/desktop/execinfocore',
		desktop + '/execinfo.c', '--arch', arch, '--header', desktop + '/execinfo_compat.h'])!
	b.run([root + '/build-support/compile-v-module', root + '/desktop/gpucore',
		desktop + '/gpu-present-soft.c', '--arch', arch, '--header', app + '/gpu_present.h'])!
	b.run([root + '/build-support/run-v-tool.sh', root + '/build-support/stage-v-runtime.v', runtime])!
	generated := desktop + '/desktop.c'
	lookup := '@vlib|${modules}|@vmodules|${root}|${root}/third_party|${root}/tools/accounts'
	b.run([b.host.v, '-no-memory-limit', '-os', 'linux', '-arch', arch, '-gc', 'none', '-manualfree',
		'-enable-globals', '-prod', '-d', 'glibc', '-d', 'ui2_headless', '-path', lookup, '-o',
		generated, app])!
	binary := desktop + '/diagnostics-fixture'
	b.link_static(binary, [generated, desktop + '/execinfo.c', desktop + '/gpu-present-soft.c',
		runtime + '/segfault_handler_nix.c', runtime + '/execute_capture_nix.c',
		runtime + '/fontstash_impl.c'],
		[app, runtime])!
	return binary
}

fn (b Builder) build_diagnostics(binary string) ! {
	root := b.host.root
	arch := if b.host.arch == 'aarch64' { 'arm64' } else { 'amd64' }
	generated := b.work + '/diagnostics.c'
	b.run([b.host.v, '-os', 'linux', '-arch', arch, '-gc', 'none', '-manualfree', '-prod', '-d',
		'no_backtrace', '-d', 'no_segfault_handler', '-path', '@vlib|@vmodules|${root}', '-o',
		generated, root + '/desktop/services/diagnostics'])!
	runtime := b.work + '/v-runtime'
	b.link_static(binary, [generated, runtime + '/execute_capture_nix.c'], [runtime])!
}

fn (b Builder) build_ping_client(binary string) ! {
	arch := if b.host.arch == 'aarch64' { 'arm64' } else { 'amd64' }
	generated := b.work + '/ping-client.c'
	b.run([b.host.v, '-os', 'linux', '-arch', arch, '-gc', 'none', '-manualfree', '-prod', '-d',
		'no_backtrace', '-d', 'no_segfault_handler', '-o', generated,
		b.host.root + '/tests/wine-host/ping-client.v'])!
	lib := b.sysroot + '/usr/lib'
	b.run([b.llvm + '/clang', '--target=${b.host.arch}-linux-musl', '-no-pie', '-nostdinc', '-nostdlib',
		'-isystem', b.gcc + '/include', '-isystem', b.sysroot + '/usr/include', '-D_GNU_SOURCE',
		'-O2', '-w', lib + '/crt1.o', lib + '/crti.o', b.gcc + '/crtbegin.o', generated,
		b.work + '/v-runtime/execute_capture_nix.c', '-L' + lib, '-L' + b.gcc, '-lX11', '-lgcc_eh',
		'-lc', '-lgcc', '-lm', '-lpthread', b.gcc + '/crtend.o', lib + '/crtn.o', '-fuse-ld=lld',
		'-Wl,--dynamic-linker=/lib/ld-musl-${b.host.arch}.so.1', '-o', binary])!
}

fn (b Builder) stage_libraries(extras string, binaries []string) ! {
	mut pending := binaries.clone()
	mut copied := map[string]bool{}
	mut examined := 0
	for pending.len > 0 {
		path := pending.pop()
		examined++
		log := b.work + '/needed-${examined}.log'
		hwhost.run_tool([b.llvm + '/llvm-readelf', '-d', path], {}, log, 30)!
		for line in os.read_file(log)!.split_into_lines() {
			if !line.contains('(NEEDED)') { continue }
			name := line.all_after('[').all_before(']')
			if name == '' || name in ['.', '..'] || name.contains('/') {
				return error('invalid ELF library name')
			}
			if name in copied { continue }
			mut source := ''
			for directory in [b.sysroot + '/lib', b.sysroot + '/usr/lib', b.userland + '/lib',
				b.userland + '/usr/lib'] {
				if os.is_file(directory + '/' + name) {
					source = directory + '/' + name
					break
				}
			}
			if source == '' { return error('missing X11 dependency ${name} for ${path}') }
			copied[name] = true
			os.cp(os.real_path(source), extras + '/usr/lib/' + name)!
			pending << source
		}
	}
}

fn (b Builder) stage_runtime() !string {
	root := b.host.root
	extras := b.work + '/extras'
	for path in ['/bin', '/etc', '/lib', '/usr/bin', '/usr/lib', '/usr/share', '/usr/share/X11'] {
		os.mkdir_all(extras + path)!
	}
	bridge := b.work + '/vinix-wine-host'
	hwhost.run_tool([root + '/build-support/xorg-server/build-wine-host.sh', b.host.arch, b.x11,
		b.userland, '--output=' + bridge], {
		'VINIX_X11_SYSROOT': b.sysroot
		'LLVM_BIN':          b.llvm
		'V':                 b.host.v
	},
		b.work + '/bridge.log', 300)!
	os.cp(bridge, extras + '/usr/bin/vinix-wine-host')!
	mut binaries := [bridge]
	for name in ['Xvfb', 'xkbcomp', 'xclock'] {
		source := b.x11 + '/usr/bin/' + name
		os.cp(source, extras + '/usr/bin/' + name)!
		binaries << source
	}
	client := extras + '/usr/bin/vinix-ping-client'
	b.build_ping_client(client)!
	binaries << client
	shell := b.userland + '/bin/busybox'
	os.cp(shell, extras + '/bin/sh')!
	binaries << shell
	b.stage_libraries(extras, binaries)!
	loader := '/lib/ld-musl-${b.host.arch}.so.1'
	os.cp(os.real_path(b.sysroot + loader), extras + loader)!
	b.run(['cp', '-Rp', b.x11 + '/usr/share/X11/xkb', extras + '/usr/share/X11/xkb'])!
	b.run(['cp', '-Rp', b.x11 + '/usr/share/fonts', extras + '/usr/share/fonts'])!
	os.write_file(extras + '/etc/passwd', 'root:x:0:0:root:/root:/bin/sh\nx11-fixture:x:1000:1000:X11 fixture:/home/x11-fixture:/bin/sh\n')!
	os.write_file(extras + '/etc/group', 'root:x:0:\nx11-fixture:x:1000:\n')!
	b.build_diagnostics(extras + '/usr/bin/vinix-diagnostics')!
	return extras
}

fn qualify() ! {
	if os.args.len != 8 || os.args[1] !in ['aarch64', 'x86_64'] {
		return error('usage: diagnostics-guest ARCH NEW_WORK KERNEL UI2 X11_STAGING X11_SYSROOT USERLAND_STAGING')
	}
	arch := os.args[1]
	work := os.abs_path(os.args[2])
	kernel := os.real_path(os.args[3])
	ui2 := os.real_path(os.args[4])
	x11 := os.real_path(os.args[5])
	sysroot := os.real_path(os.args[6])
	userland := os.real_path(os.args[7])
	if os.exists(work) { return error('output directory already exists: ' + work) }
	if !os.is_file(kernel) || !os.is_file(ui2 + '/v.mod') || !os.is_file(x11 + '/usr/bin/Xvfb')
		|| !os.is_file(sysroot + '/usr/lib/libc.a') || !os.is_file(userland + '/bin/busybox') {
		return error('missing kernel, desktop source or staged X11 toolchain input')
	}
	root := hwhost.find_root(@FILE)!
	host := hwhost.find_host(root, arch, '')!
	gcc_parent := userland + '/usr/lib/gcc/${arch}-alpine-linux-musl'
	mut versions := os.ls(gcc_parent)!.filter(os.is_file(gcc_parent + '/' + it + '/libgcc.a'))
	versions.sort()
	if versions.len == 0 { return error('missing target GCC runtime below ' + gcc_parent) }
	llvm := os.getenv_opt('LLVM_BIN') or { os.dir(os.find_abs_path_of_executable('llvm-readelf')!) }
	b := Builder{host, work, x11, sysroot, userland, gcc_parent + '/' + versions.last(), llvm}
	os.mkdir_all(work)!
	guest := b.build_desktop_fixture(ui2)!
	extras := b.stage_runtime()!
	mut selected := map[string]string{}
	for path in [kernel, guest, extras + '/usr/bin/vinix-wine-host', extras + '/usr/bin/Xvfb',
		extras + '/usr/bin/xclock', extras + '/usr/bin/vinix-ping-client',
		extras + '/usr/bin/vinix-diagnostics'] {
		selected[path] = sha256.sum(os.read_bytes(path)!).hex()
	}
	os.write_file(work + '/input-sha256.json', json2.encode(selected) + '\n')!
	scenario := hwhost.Scenario{
		name:         fixture_name
		arches:       [arch]
		qemu_aarch64: ['-nic', 'none']
		qemu_x86_64:  ['-nic', 'none']
		required:     ['HWTEST START ' + fixture_name,
			'HWTEST INFO hosted X11 authenticated reply, stalled server timeout, and late reply PASS',
			'HWTEST INFO hosted X11 actual client crash, reaping, and redacted export PASS',
			'HWTEST INFO hosted X11 EWMH ping recovery, server stall, and replacement controls PASS',
			'HWTEST PASS ' + fixture_name]
		ending:       .poweroff
	}
	outcome := hwhost.run_scenario(host, scenario, hwhost.Run{
		kernel:  kernel
		guest:   guest
		extras:  extras
		state:   work + '/boot'
		timeout: 220
		keep:    true
	})
	os.write_file(work + '/outcome.json', json2.encode(outcome) + '\n')!
	if !outcome.passed || outcome.interrupted {
		return error('hosted X11 diagnostic guest failed: ${outcome.reason}\n${outcome.tail.join('\n')}')
	}
	println('HOSTED X11 DIAGNOSTIC GUEST PASS ${arch} ${outcome.seconds:.1f}s')
}

fn main() {
	qualify() or {
		eprintln(err)
		exit(1)
	}
}
