// SPDX-License-Identifier: GPL-2.0-or-later
// Boots gfx/tools/gpucheck.v, built with the Mesa backend, as PID 1 of an
// AArch64 QEMU machine with Mesa's libraries and no GPU. Mesa executes the
// compute shader on the CPU (llvmpipe), which is slow and gives the same
// pixels any driver must: gpucheck compares them with gfx's CPU executor.
//
//	v run gfx/tools/mesa_vm.v [--kernel-dir DIR] [--mesa DIR] [--sysroot DIR]
//	                          [--work DIR]
//
// --mesa is a staging tree with Mesa and what it links to, --sysroot a musl
// development tree with EGL and GLES headers; both default to the X11 layer's.
module main

import os
import time

fn run(argv []string) ! {
	result := os.exec(argv)
	if result.exit_code != 0 {
		return error('${argv[0]} failed:\n${result.output}')
	}
}

fn option(name string, fallback string) string {
	index := os.args.index(name)
	return if index >= 0 && index + 1 < os.args.len { os.args[index + 1] } else { fallback }
}

fn main() {
	root := os.real_path(os.join_path(@DIR, '..', '..'))
	kernel := option('--kernel-dir', root + '/kernel')
	mesa := option('--mesa', root + '/build-aarch64-x11/staging')
	sysroot := option('--sysroot', root + '/build-aarch64-x11/sysroot')
	toolchain := option('--toolchain', root + '/build-aarch64-userland/staging')
	work := option('--work', os.join_path(os.temp_dir(), 'vinix-gfx-mesa-${os.getpid()}'))
	v := os.getenv_opt('V') or { @VEXE }
	llvm := os.getenv_opt('LLVM_BIN') or { '/opt/homebrew/opt/llvm/bin' }
	if os.exists(work) {
		eprintln('--work must name a new directory: ${work}')
		exit(2)
	}
	gcc_root := toolchain + '/usr/lib/gcc/aarch64-alpine-linux-musl'
	gcc_versions := os.ls(gcc_root) or {
		eprintln('no musl toolchain at ${toolchain}')
		exit(2)
	}
	gcc := gcc_root + '/' + gcc_versions.sorted().last()
	os.mkdir_all(work + '/rootfs/sbin')!
	os.mkdir_all(work + '/rootfs/lib')!
	os.mkdir_all(work + '/rootfs/root')!
	os.mkdir_all(work + '/rootfs/tmp')!
	os.mkdir_all(work + '/rootfs/usr/lib/xorg/modules')!

	println('==> Building gpucheck with the Mesa backend for aarch64-linux-musl')
	run([v, '-os', 'linux', '-arch', 'arm64', '-gc', 'none', '-manualfree', '-d', 'no_backtrace',
		'-d', 'no_segfault_handler', '-d', 'gfx_mesa', '-path', '@vlib|@vmodules|' + root, '-o',
		work + '/gpucheck.c', root + '/gfx/tools/gpucheck.v'])!
	run([llvm + '/clang', '--target=aarch64-linux-musl', '--sysroot=' + sysroot,
		'--gcc-install-dir=' + gcc, '-static-libgcc', '-isystem',
		root + '/build-support/aarch64-cc-shim', '-D_GNU_SOURCE', '-O2', '-fno-pie', '-no-pie',
		'-fno-stack-protector', '-w', work + '/gpucheck.c', '-L' + mesa + '/usr/lib',
		'-Wl,-rpath-link,' + mesa + '/usr/lib', '-Wl,--allow-shlib-undefined',
		'-Wl,-dynamic-linker,/lib/ld-musl-aarch64.so.1', '-lEGL', '-lGLESv2', '-lgcc_eh', '-lm',
		'-fuse-ld=lld', '-B' + llvm, '-o', work + '/gpucheck'])!
	os.chmod(work + '/gpucheck', 0o755)!
	// Mesa, LLVM and the libraries they name, with symlinks kept.
	for entry in os.ls(mesa + '/usr/lib')! {
		if entry.contains('.so') {
			run(['cp', '-a', mesa + '/usr/lib/' + entry, work + '/rootfs/usr/lib/'])!
		}
	}
	run(['cp', '-a', mesa + '/usr/lib/xorg/modules/dri', work + '/rootfs/usr/lib/xorg/modules/'])!
	for library in ['libgcc_s.so.1', 'libstdc++.so.6', 'libz.so.1', 'libffi.so.8', 'libxml2.so.2'] {
		for from in [toolchain + '/usr/lib/', toolchain + '/lib/'] {
			if os.exists(from + library) && !os.exists(work + '/rootfs/usr/lib/' + library) {
				run(['cp', '-L', from + library, work + '/rootfs/usr/lib/' + library])!
			}
		}
	}
	run(['cp', '-L', toolchain + '/lib/ld-musl-aarch64.so.1', work + '/rootfs/lib/'])!
	run(['tar', '--format=ustar', '-cf', work + '/initramfs.tar', '-C', work + '/rootfs', '.'])!

	println('==> Booting it as PID 1')
	mut env := os.environ()
	env['VINIX_KERNEL_DIR'] = kernel
	env['VINIX_INITRAMFS'] = work + '/initramfs.tar'
	env['VINIX_BOOT_DISK'] = work + '/boot.img'
	env['VINIX_EFIVARS'] = work + '/efivars.fd'
	env['VINIX_QEMU_PACKAGE_STORE'] = work + '/packages.tar'
	env['VINIX_QEMU_PERSIST_DISK'] = work + '/root.ext2'
	env['VINIX_QEMU_PERSIST_SIZE_MB'] = '64'
	env['VINIX_QEMU_PACKAGE_STORE_PORT'] = '18094'
	env['VINIX_MONITOR_SOCKET'] = work + '/monitor'
	env['VINIX_QMP_SOCKET'] = work + '/qmp'
	env.delete('VINIX_QEMU_PERSIST')
	if 'VINIX_QEMU_BIN' !in env && os.is_file('/opt/homebrew/bin/qemu-system-aarch64') {
		env['VINIX_QEMU_BIN'] = '/opt/homebrew/bin/qemu-system-aarch64'
	}
	mut qemu := os.new_process(root + '/scripts/run-aarch64.sh')
	qemu.set_args(['--no-build', '--serial', '--mem=4096', '--guest-init=' + work + '/gpucheck'])
	qemu.set_environment(env)
	qemu.set_work_folder(root)
	qemu.set_redirect_stdio()
	qemu.run()
	deadline := time.now().add(20 * time.minute)
	mut output := ''
	for qemu.is_alive() && time.now() < deadline && !output.contains('GFX GPU CHECK:') {
		for stream in [os.ChildProcessPipeKind.stdout, .stderr] {
			if qemu.is_pending(stream) {
				text := if stream == .stdout { qemu.stdout_read() } else { qemu.stderr_read() }
				print(text)
				flush_stdout()
				output += text
			}
		}
		time.sleep(100 * time.millisecond)
	}
	time.sleep(2 * time.second)
	if qemu.is_alive() {
		qemu.signal_kill()
	}
	qemu.wait()
	// What the guest printed just before QEMU exited may still be in the pipes.
	output += qemu.stdout_slurp() + qemu.stderr_slurp()
	qemu.close()
	os.write_file(work + '/serial.log', output)!
	passed := output.contains('GFX GPU CHECK: PASS')
	println(if passed { 'gfx Mesa backend: PASS' } else { 'gfx Mesa backend: FAIL' })
	exit(if passed { 0 } else { 1 })
}
