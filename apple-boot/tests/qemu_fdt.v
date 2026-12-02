// SPDX-License-Identifier: GPL-2.0-or-later
module main

import boottools
import crypto.sha256
import encoding.binary
import hosttest
import json2
import os
import qmpclient
import time

fn verify_image(output string, key string, work string) ! {
	boot := os.read_bytes(output + '/boot.img')!
	assert boot.len == 64 * 1024 * 1024
	assert boot[..8].bytestr() == 'ANDROID!'
	assert binary.little_endian_u32_at(boot, 20) == 1584
	assert binary.little_endian_u32_at(boot, 40) == 4

	image_size := int(binary.little_endian_u32_at(boot, 8))
	assert image_size > 64 && image_size < boot.len - 4096
	image := boot[4096..4096 + image_size]
	assert image[56..60].bytestr() == 'ARM\x64'
	assert binary.little_endian_u64_at(image, 16) == u64(image_size)
	os.write_file_array(output + '/Image', image)!

	footer := boot[boot.len - 64..]
	assert footer[..4].bytestr() == 'AVBf'
	original_size := int(binary.big_endian_u64_at(footer, 12))
	vbmeta_offset := int(binary.big_endian_u64_at(footer, 20))
	vbmeta_size := int(binary.big_endian_u64_at(footer, 28))
	assert original_size > 4096 + image_size && original_size == vbmeta_offset
	assert vbmeta_size >= 1096 && vbmeta_offset + vbmeta_size < boot.len - 64
	vbmeta := boot[vbmeta_offset..vbmeta_offset + vbmeta_size]
	assert vbmeta[..4].bytestr() == 'AVB0'
	assert binary.big_endian_u32_at(vbmeta, 28) == 1
	auth_size := int(binary.big_endian_u64_at(vbmeta, 12))
	assert auth_size == 320
	aux := vbmeta[256 + auth_size..]
	assert binary.big_endian_u64(aux) == 2
	assert binary.big_endian_u64_at(aux, 16) == u64(original_size)
	assert aux[132..136].bytestr() == 'boot'
	mut payload := aux[136..168].clone()
	payload << boot[..original_size]
	assert sha256.sum(payload) == aux[168..200]

	mut signed := vbmeta[..256].clone()
	signed << aux
	assert sha256.sum(signed) == vbmeta[256..288]
	os.write_file_array(work + '/signed', signed)!
	os.write_file_array(work + '/signature', vbmeta[288..544])!
	hosttest.run(['openssl', 'pkey', '-in', key, '-pubout', '-out', output + '/test-public.pem'],
		output + '/openssl-public.log')!
	hosttest.run(['openssl', 'dgst', '-sha256', '-verify', output + '/test-public.pem', '-signature',
		work + '/signature', work + '/signed'], output + '/openssl-verify.log')!
}

fn no_cancel() bool {
	return false
}

fn boot_in_qemu(output string, socket string, virtualization string) ! {
	path := output + '/el2-' + virtualization
	serial := path + '-serial.log'
	mut vm := os.new_process(os.find_abs_path_of_executable('qemu-system-aarch64')!)
	vm.set_args(['-machine', 'virt,gic-version=3,virtualization=' + virtualization, '-cpu', 'cortex-a55',
		'-accel', 'tcg', '-m', '512M', '-smp', '1', '-display', 'none', '-monitor', 'none', '-serial',
		'file:' + serial, '-qmp', 'unix:' + socket + ',server=on,wait=off', '-dtb',
		output + '/virt.dtb', '-kernel', output + '/Image', '-no-reboot'])
	vm.run()
	defer {
		if vm.is_alive() {
			vm.signal_kill()
		}
		vm.wait()
		vm.close()
		os.rm(socket) or {}
	}
	end := time.sys_mono_now() + u64(40 * time.second)
	mut console := ''
	for vm.is_alive() && time.sys_mono_now() < end {
		console = os.read_file(serial) or { '' }
		if console.contains('Vinix boot complete.') {
			break
		}
		time.sleep(25 * time.millisecond)
	}
	for line in ['gic done (FDT)', 'cpuidle: driver wfi', 'Vinix ARM64 userspace started.',
		'Software framebuffer ready at /dev/fb0.', 'Vinix boot complete.'] {
		if !console.contains(line) {
			return error('Missing "${line}" in ${serial}')
		}
	}
	if console.contains('PANIC') {
		return error('Kernel panic in ' + serial)
	}
	mut monitor := qmpclient.connect_checked(socket, time.sys_mono_now() + u64(5 * time.second),
		no_cancel)!
	defer { monitor.close() }
	monitor.command('stop', {})!
	monitor.command('pmemsave', {
		'val':      json2.Any(u64(0x58000000))
		'size':     json2.Any(2560 * 480)
		'filename': json2.Any(path + '-framebuffer.bin')
	})!
	pixels := os.read_bytes(path + '-framebuffer.bin')!
	mut colors := map[u32]bool{}
	for i := 0; i + 4 <= pixels.len; i += 4 {
		colors[binary.little_endian_u32_at(pixels, i)] = true
	}
	if pixels.len != 2560 * 480 || colors.len < 2 {
		return error('The software console did not draw into the reserved scanout')
	}
	println('EL2 ${virtualization}: GIC, PID 1, timer and software framebuffer passed')
}

fn run() ! {
	if os.args.len != 4 {
		return error('Usage: qemu_fdt KERNEL_ELF LOADER_BUILD_DIR NEW_RESULTS_DIR')
	}
	root := hosttest.root()
	kernel := hosttest.module_resolve(os.args[1])!
	build := hosttest.module_resolve(os.args[2])!
	output := hosttest.work_dir(os.args[3], '')!
	work := hosttest.work_dir('', 'vinix-fdt-test-')!
	defer { hosttest.remove_work_dir(work) or { eprintln(err) } }
	key := work + '/test-key.pem'
	hosttest.run(['openssl', 'genpkey', '-algorithm', 'RSA', '-pkeyopt', 'rsa_keygen_bits:2048',
		'-out', key], '')!
	boottools.pixel_cli(['--kernel', kernel, '--build-dir', build, '--key', key, '--output',
		output + '/boot.img'])!
	verify_image(output, key, work)!
	hosttest.run(['dtc', '-I', 'dts', '-O', 'dtb', '-o', output + '/virt.dtb',
		root + '/apple-boot/tests/fdt_virt.dts'], output + '/dtc.log')!
	for virtualization in ['on', 'off'] {
		boot_in_qemu(output, work + '/qmp', virtualization)!
	}
	println('Signed Android v4 boot image and QEMU evidence in ' + output)
}

fn main() {
	run() or {
		eprintln(err)
		exit(1)
	}
}
