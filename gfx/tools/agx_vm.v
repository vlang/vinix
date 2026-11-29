// SPDX-License-Identifier: GPL-2.0-or-later
// Boots gfx/tools/agxcheck.v as PID 1 of an AArch64 QEMU machine whose
// kernel runs the fake G17 GPU driver (vinix.fake_g17=1), so gfx's Apple GPU
// backend talks to the kernel's real Asahi DRM code: GET_PARAMS, VM_CREATE,
// GEM_CREATE, GEM_MMAP_OFFSET, mmap, GEM_BIND, unbind and GEM_CLOSE. The fake
// driver does not execute GPU work, and gfx sends it none.
//
//	v run gfx/tools/agx_vm.v [--kernel-dir DIR] [--sysroot DIR] [--work DIR]
//
// The kernel directory needs bin/vinix (make -C kernel ARCH=aarch64). The
// sysroot is the Alpine musl staging the desktop links against. Everything
// this runner writes goes under --work, a new directory. run-aarch64.sh does
// not: a --guest-init boot writes the shared /tmp/vinix-initramfs.tar, so do
// not run this beside another --guest-init boot.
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
	sysroot := option('--sysroot', os.getenv_opt('VINIX_AARCH64_SYSROOT') or {
		root + '/build-aarch64-userland/staging'
	})
	work := option('--work', os.join_path(os.temp_dir(), 'vinix-gfx-agx-${os.getpid()}'))
	v := os.getenv_opt('V') or { @VEXE }
	llvm := os.getenv_opt('LLVM_BIN') or { '/opt/homebrew/opt/llvm/bin' }
	if os.exists(work) {
		eprintln('--work must name a new directory: ${work}')
		exit(2)
	}
	if !os.is_file(kernel + '/bin/vinix') {
		eprintln('no kernel at ${kernel}/bin/vinix; build it with make -C kernel ARCH=aarch64')
		exit(2)
	}
	gcc_versions := os.ls(sysroot + '/usr/lib/gcc/aarch64-alpine-linux-musl') or {
		eprintln('no musl sysroot at ${sysroot}')
		exit(2)
	}
	gcc := sysroot + '/usr/lib/gcc/aarch64-alpine-linux-musl/' + gcc_versions.sorted().last()
	os.mkdir_all(work + '/rootfs/sbin')!
	os.mkdir_all(work + '/rootfs/root')!
	os.mkdir_all(work + '/rootfs/tmp')!

	println('==> Building agxcheck for aarch64-linux-musl')
	run([v, '-os', 'linux', '-arch', 'arm64', '-gc', 'none', '-manualfree', '-d', 'no_backtrace',
		'-d', 'no_segfault_handler', '-path', '@vlib|@vmodules|' + root, '-o', work + '/agxcheck.c',
		root + '/gfx/tools/agxcheck.v'])!
	run([llvm + '/clang', '--target=aarch64-linux-musl', '-static', '-nostdinc', '-nostdlib', '-isystem',
		root + '/build-support/aarch64-cc-shim', '-isystem', gcc + '/include', '-isystem',
		sysroot + '/usr/include', '-D_GNU_SOURCE', '-O2', '-fno-stack-protector', '-w',
		sysroot + '/usr/lib/crt1.o', sysroot + '/usr/lib/crti.o', gcc + '/crtbeginT.o',
		work + '/agxcheck.c', '-L' + sysroot + '/usr/lib', '-L' + gcc, '-lgcc_eh', '-lc', '-lgcc',
		'-lm', gcc + '/crtend.o', sysroot + '/usr/lib/crtn.o', '-fuse-ld=lld', '-B' + llvm, '-o',
		work + '/agxcheck'])!
	os.chmod(work + '/agxcheck', 0o755)!
	run(['tar', '--format=ustar', '-cf', work + '/initramfs.tar', '-C', work + '/rootfs', '.'])!

	println('==> Booting it as PID 1 with the fake G17 driver')
	mut env := os.environ()
	env['VINIX_KERNEL_DIR'] = kernel
	env['VINIX_INITRAMFS'] = work + '/initramfs.tar'
	env['VINIX_BOOT_DISK'] = work + '/boot.img'
	env['VINIX_EFIVARS'] = work + '/efivars.fd'
	env['VINIX_QEMU_PACKAGE_STORE'] = work + '/packages.tar'
	env['VINIX_QEMU_PERSIST_DISK'] = work + '/root.ext2'
	env['VINIX_QEMU_PERSIST_SIZE_MB'] = '64'
	env['VINIX_QEMU_PACKAGE_STORE_PORT'] = '18093'
	env['VINIX_MONITOR_SOCKET'] = work + '/monitor'
	env['VINIX_QMP_SOCKET'] = work + '/qmp'
	env.delete('VINIX_QEMU_PERSIST')
	// The driver alone; --fake-g17 would also stage Mesa, which gfx does not use.
	// Stock QEMU: the GPU is the kernel's fake driver, not an emulated device.
	if 'VINIX_QEMU_BIN' !in env && os.is_file('/opt/homebrew/bin/qemu-system-aarch64') {
		env['VINIX_QEMU_BIN'] = '/opt/homebrew/bin/qemu-system-aarch64'
	}
	env['VINIX_CMDLINE'] = ((env['VINIX_CMDLINE'] or { '' }) + ' vinix.fake_g17=1').trim_space()
	mut qemu := os.new_process(root + '/scripts/run-aarch64.sh')
	qemu.set_args(['--no-build', '--serial', '--mem=2048', '--guest-init=' + work + '/agxcheck'])
	qemu.set_environment(env)
	qemu.set_work_folder(root)
	qemu.set_redirect_stdio()
	qemu.run()
	deadline := time.now().add(10 * time.minute)
	mut output := Output{}
	for qemu.is_alive() && time.now() < deadline && output.verdict == '' {
		if qemu.is_pending(.stdout) {
			output.add(qemu.stdout_read())
		}
		if qemu.is_pending(.stderr) {
			output.add(qemu.stderr_read())
		}
		time.sleep(100 * time.millisecond)
	}
	// The guest powers off after its verdict; stop QEMU if it has not.
	if output.verdict != '' {
		time.sleep(2 * time.second)
	}
	if qemu.is_alive() {
		qemu.signal_term()
	}
	qemu.wait()
	// What the guest printed just before QEMU exited may still be in the pipes.
	output.add(qemu.stdout_slurp())
	output.add(qemu.stderr_slurp())
	output.add('\n')
	qemu.close()
	os.write_file(work + '/serial.log', output.lines.join('\n'))!
	if output.verdict != 'PASS' {
		eprintln('GFX AGX VM: FAIL (${if output.verdict == '' {
			'no verdict'
		} else {
			output.verdict
		}}); serial log in ${work}/serial.log')
		exit(1)
	}
	println('GFX AGX VM: PASS (serial log in ${work}/serial.log)')
}

// Output collects the runner's output into whole lines, whatever sizes the
// pipe reads come in, and picks out the check's lines.
struct Output {
mut:
	partial string
	lines   []string
	verdict string
}

fn (mut o Output) add(text string) {
	mut rest := o.partial + text
	for {
		end := rest.index('\n') or { break }
		line := rest[..end].trim_right('\r')
		rest = rest[end + 1..]
		o.lines << line
		if line.contains('gfx-agx:') || line.contains('GFX AGX CHECK') {
			println(line.trim_space())
		} else if line.starts_with('ERROR') {
			eprintln(line)
		}
		if line.contains('GFX AGX CHECK:') && o.verdict == '' {
			o.verdict = line.all_after('GFX AGX CHECK:').trim_space().all_before(' ')
		}
	}
	o.partial = rest
}
