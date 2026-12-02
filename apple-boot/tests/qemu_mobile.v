// SPDX-License-Identifier: GPL-2.0-or-later
module main

import boottools
import encoding.binary
import hosttest
import json2
import os
import qmpclient
import time

const width = 1080
const height = 2400
const framebuffer_base = u64(0x58000000)

fn qmp_cancelled() bool {
	return false
}

fn stage_desktop(root string, work string, desktop_path string, output string) !string {
	staging := work + '/root'
	for path in ['sbin', 'root', 'home', 'etc', 'run', 'tmp', 'var/run', 'usr/bin',
		'usr/share/vinix/icons'] {
		os.mkdir_all(staging + '/' + path)!
	}
	os.cp(desktop_path, staging + '/usr/bin/vinix-desktop')!
	os.chmod(staging + '/usr/bin/vinix-desktop', 0o755)!
	os.symlink('/usr/bin/vinix-desktop', staging + '/sbin/init')!
	os.write_file(staging + '/etc/passwd', 'root:x:0:0:root:/root:/bin/sh\n')!
	os.write_file(staging + '/etc/group', 'root:x:0:\n')!
	// A disposable legacy profile lets the real compositor open directly to
	// the desktop in this RAM-only fixture.
	profile := staging + '/root/.vinix-user'
	os.write_file(profile, 'version=1\nname=506978656c2044656d6f\nkdf=scrypt\nn=16384\nr=8\np=1\nsalt=' +
		'00'.repeat(16) + '\nhash=' + '00'.repeat(32) + '\n')!
	os.chmod(profile, 0o600)!
	assets := root + '/desktop/assets'
	for name in os.ls(assets)! {
		if name.ends_with('.qoi') {
			os.cp(assets + '/' + name, staging + '/usr/share/vinix/icons/' + name)!
		}
	}
	initramfs := work + '/desktop.tar.gz'
	mut env := os.environ()
	env['COPYFILE_DISABLE'] = '1'
	hosttest.command(['tar', '--format', 'ustar', '--uid', '0', '--gid', '0', '-czf', initramfs,
		'-C', staging, '.'], output + '/initramfs.log', 90, env)!
	return initramfs
}

fn configure_dtb(root string, output string) ! {
	dtb := output + '/mobile.dtb'
	hosttest.run(['dtc', '-I', 'dts', '-O', 'dtb', '-o', dtb, root + '/apple-boot/tests/fdt_virt.dts'], output + '/dtc.log')!
	for property, value in {
		'width':  width
		'height': height
		'stride': width * 4
	} {
		hosttest.run(['fdtput', '-t', 'u', dtb, '/chosen/framebuffer', property, value.str()], '')!
	}
	hosttest.run(['fdtput', '-t', 'x', dtb, '/reserved-memory/splash@58000000', 'reg', '0',
		framebuffer_base.hex(), '0', (width * height * 4).hex()], '')!
}

fn capture(output string, socket string, image string) ! {
	serial := output + '/serial.log'
	qemu := os.find_abs_path_of_executable('qemu-system-aarch64')!
	args := ['-machine', 'virt,gic-version=3,virtualization=on', '-cpu', 'cortex-a55', '-accel',
		'tcg', '-m', '512M', '-smp', '1', '-display', 'none', '-monitor', 'none', '-serial',
		'file:' + serial, '-qmp', 'unix:' + socket + ',server=on,wait=off', '-dtb',
		output + '/mobile.dtb', '-kernel', image, '-no-reboot']
	mut command := [qemu]
	command << args
	os.write_file(output + '/qemu-command.txt', command.map(os.quoted_path(it)).join(' ') + '\n')!
	mut vm := os.new_process(qemu)
	vm.set_args(args)
	vm.run()
	defer {
		if vm.is_alive() {
			vm.signal_kill()
		}
		vm.wait()
		vm.close()
		os.rm(socket) or {}
	}
	deadline := time.sys_mono_now() + u64(90 * time.second)
	mut console := ''
	for vm.is_alive() && time.sys_mono_now() < deadline {
		console = os.read_file(serial) or { '' }
		if console.contains('vinix-desktop: ready') {
			break
		}
		time.sleep(100 * time.millisecond)
	}
	if !console.contains('vinix-desktop: ready') {
		return error('Desktop did not reach its session-ready marker. See ' + serial)
	}
	if !console.contains('using driver simplefb and mode ${width}x${height}x32')
		|| !console.contains('vinix-desktop: drawing with software on CPU') {
		return error('Desktop did not use the expected software framebuffer. See ' + serial)
	}

	// The release build publishes readiness during startup, before the first
	// present. The bottom of the scanout turns into the taskbar once it draws.
	mut monitor := qmpclient.connect_checked(socket, time.sys_mono_now() + u64(45 * time.second),
		qmp_cancelled)!
	defer { monitor.close() }
	raw := output + '/framebuffer.bgra'
	args_save := {
		'val':      json2.Any(framebuffer_base)
		'size':     json2.Any(width * height * 4)
		'filename': json2.Any(raw)
	}
	mut presented := false
	until := time.sys_mono_now() + u64(35 * time.second)
	for time.sys_mono_now() < until {
		monitor.command('pmemsave', args_save)!
		pixels := os.read_bytes(raw)!
		// Both rounded button faces and the contrasting bar background are
		// below the desktop work area in the portrait layout.
		button := binary.little_endian_u32_at(pixels, ((height - 46) * width + 52) * 4) & 0xffffff
		bar := binary.little_endian_u32_at(pixels, ((height - 10) * width + 52) * 4) & 0xffffff
		if bar != 0 && button != bar {
			presented = true
			break
		}
		time.sleep(250 * time.millisecond)
	}
	if !presented {
		return error('The desktop did not present the portrait taskbar')
	}
	monitor.command('stop', {})!
	monitor.command('pmemsave', args_save)!
	png := output + '/vinix-pixel-6a.png'
	hosttest.run(['magick', '-size', '${width}x${height}', '-depth', '8', 'bgra:' + raw, '-alpha',
		'off', png], output + '/png.log')!
	data := os.read_bytes(png)!
	if binary.big_endian_u32_at(data, 16) != width || binary.big_endian_u32_at(data, 20) != height {
		return error('The PNG geometry differs from the Pixel 6a framebuffer')
	}
	println(png)
}

fn run() ! {
	if os.args.len != 5 {
		return error('Usage: qemu_mobile KERNEL_ELF LOADER_BUILD_DIR DESKTOP_ELF NEW_RESULTS_DIR')
	}
	root := hosttest.root()
	kernel := hosttest.module_resolve(os.args[1])!
	build := hosttest.module_resolve(os.args[2])!
	desktop_path := hosttest.module_resolve(os.args[3])!
	output := hosttest.work_dir(os.args[4], '')!
	work := hosttest.work_dir('', 'vinix-mobile-shot-')!
	defer { hosttest.remove_work_dir(work) or { eprintln(err) } }
	initramfs := stage_desktop(root, work, desktop_path, output)!
	configure_dtb(root, output)!
	image := work + '/Image'
	boottools.pixel_cli(['--raw', '--kernel', kernel, '--build-dir', build, '--initramfs', initramfs,
		'--output', image])!
	capture(output, work + '/qmp', image)!
}

fn main() {
	run() or {
		eprintln(err)
		exit(1)
	}
}
