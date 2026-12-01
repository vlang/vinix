// SPDX-License-Identifier: GPL-2.0-or-later
module main

import os
import rand
import time

fn main() {
	if os.args.len !in [3, 4] || os.args[1] !in ['x86_64', 'aarch64']
		|| (os.args.len == 4 && os.args[3] != '--desktop') {
		eprintln('usage: boot.v x86_64|aarch64 ISO [--desktop]')
		exit(2)
	}
	boot(os.args[1], os.abs_path(os.args[2]), os.args.len == 4) or {
		eprintln('FuseCode smoke test: ${err}')
		exit(1)
	}
}

fn boot(arch string, iso string, desktop bool) ! {
	work := os.join_path(os.temp_dir(), 'vinix-fusecode-smoke-${rand.uuid_v4()}')
	println('FuseCode smoke artifacts: ${work}')
	os.mkdir_all('${work}/overlay/sbin')!
	guest := os.join_path(os.dir(@FILE), 'guest.v')
	target := if arch == 'aarch64' { 'arm64' } else { 'amd64' }
	v := os.getenv_opt('V') or { return error('V compiler path is unset') }
	mut flags := ['-os', 'linux', '-arch', target, '-cc', '${arch}-linux-musl-gcc', '-gc', 'none',
		'-prod', '-cflags', '-static -s -fno-lto']
	if desktop { flags << ['-d', 'fusecode_desktop_smoke'] }
	os.exec_opt([v, ...flags, '-o', '${work}/overlay/sbin/init', guest])!
	os.setenv('COPYFILE_DISABLE', '1', true)
	os.exec_opt(['tar', '--format=ustar', '-cf', '${work}/smoke.tar', '-C', '${work}/overlay',
		'./sbin/init'])!
	os.write_file('${work}/limine.conf', 'timeout: 0\nserial: yes\nverbose: yes\n\n/FuseCode smoke\n' +
		'    protocol: limine\n    kernel_path: boot():/boot/vinix\n    resolution: 1024x768x32\n    kaslr: no\n' +
		'    module_path: boot():/boot/initramfs.tar.gz\n    module_path: boot():/boot/fusecode-smoke.tar\n' +
		'    cmdline: vinix.disk=live\n')!
	test_iso := '${work}/smoke.iso'
	// Optical boot does not use the hybrid image's USB partition metadata.
	os.exec_opt(['xorriso', '-return_with', 'FAILURE', '32', '-indev', iso, '-outdev', test_iso,
		'-map', '${work}/limine.conf', '/boot/limine.conf', '-map', '${work}/smoke.tar',
		'/boot/fusecode-smoke.tar', '-boot_image', 'any', 'replay'])!
	qemu := os.find_abs_path_of_executable('qemu-system-${arch}')!
	serial := '${work}/serial.log'
	mut args := ['-m', '2048', '-smp', '2', '-display', 'none', '-monitor', 'none', '-serial',
		'file:${serial}', '-nic', 'none', '-no-reboot']
	if arch == 'aarch64' {
		accel := os.getenv_opt('VINIX_QEMU_ACCEL') or {
			$if macos && arm64 {
				'hvf'
			} $else {
				'tcg'
			}
		}
		default_firmware := os.join_path(os.dir(os.dir(qemu)), 'share', 'qemu', 'edk2-aarch64-code.fd')
		firmware := os.getenv_opt('VINIX_AARCH64_FIRMWARE') or { default_firmware }
		cpu := if accel == 'tcg' { 'max' } else { 'host' }
		args << ['-machine', 'virt', '-accel', accel, '-cpu', cpu, '-bios', firmware, '-device',
			'ramfb', '-device', 'virtio-scsi-pci', '-device', 'scsi-cd,drive=cd', '-drive',
			'if=none,id=cd,media=cdrom,format=raw,file=${test_iso}']
	} else {
		bundled := os.join_path(os.dir(os.dir(qemu)), 'share', 'qemu', 'edk2-x86_64-code.fd')
		firmware := os.getenv_opt('VINIX_OVMF_CODE') or {
			if os.is_file(bundled) { bundled } else { '/usr/share/OVMF/OVMF_CODE.fd' }
		}
		args << ['-machine', 'q35,smm=off', '-accel', 'tcg', '-cpu', 'max', '-drive',
			'if=pflash,format=raw,unit=0,readonly=on,file=${firmware}', '-cdrom', test_iso]
	}
	mut vm := os.new_process(qemu)
	vm.set_args(args)
	vm.run()
	defer {
		if vm.is_alive() { vm.signal_kill() }
		vm.wait()
		vm.close()
	}
	// The amd64 guest uses software emulation and inflates the full CD payload.
	deadline := time.now().add(if arch == 'x86_64' { 900 * time.second } else { 300 * time.second })
	for time.now() < deadline && vm.is_alive() {
		log := os.read_file(serial) or { '' }
		if log.contains('FUSECODE_SMOKE_PASS') {
			println('FUSECODE_SMOKE_PASS ${arch}${if desktop { ' desktop' } else { '' }}')
			return
		}
		if log.contains('FUSECODE_SMOKE_FAIL') { break }
		time.sleep(250 * time.millisecond)
	}
	return error('${arch} boot did not pass, see ${serial}')
}
