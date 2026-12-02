// SPDX-License-Identifier: GPL-2.0-or-later
module main

import crypto.sha256
import devcore
import json2
import os
import sourcecommand
import time
import vmcore

const original_text = 'vinix managed share original\n'
const updated_text = 'vinix managed share updated\n'

struct Proof {
	architecture    string
	accelerator     string
	kernel          devcore.Pin
	fixture         devcore.Pin
	serial          devcore.Pin
	original_sha256 string
	updated_sha256  string
}

fn checked(argv []string, env map[string]string, seconds f64) ! {
	result := sourcecommand.capture(argv, env, seconds, 65536, unsafe { nil })!
	if result.status != 0 {
		return error('${argv[0]} exited ${result.status}: ${result.stderr}${result.stdout}')
	}
}

fn pin(path string) !devcore.Pin {
	return devcore.Pin{os.real_path(path), devcore.file_hash(path)!}
}

fn image(root string, architecture string, kernel devcore.Pin) !devcore.Pin {
	tools := os.dir(@FILE)
	repo := os.real_path(os.join_path(tools, '../..'))
	source := pin(os.join_path(tools, 'vmfixture/vinix-share.v'))!
	cc := os.find_abs_path_of_executable('${architecture}-linux-musl-gcc')!
	arm := architecture == 'aarch64'
	generated := root + '/fixture.c'
	init := root + '/rootfs/sbin/init'
	for name in ['sbin', 'dev', 'proc', 'sys', 'tmp'] { os.mkdir_all(root + '/rootfs/' + name)! }
	mut env := os.environ()
	checked([@VEXE, '-nocache', '-gc', 'none', '-d', 'no_backtrace', '-d', 'no_segfault_handler',
		'-os', 'linux', '-arch', if arm { 'arm64' } else { 'amd64' }, '-o', generated, source.path], env, 120)!
	checked([cc, '-static', '-O2', '-std=gnu11', '-D_GNU_SOURCE', generated, '-o', init, '-lm',
		'-lpthread'],
		env, 120)!
	devcore.verify(source)!
	os.chmod(init, 0o755)!
	archive := root + '/initramfs.tar'
	env['COPYFILE_DISABLE'] = '1'
	checked(['tar', '--format=ustar', '-cf', archive, '-C', root + '/rootfs', '.'], env, 60)!
	build_arch := if arm { 'aarch64' } else { 'amd64' }
	prefix := 'VINIX_' + build_arch.to_upper()
	cache := repo + '/build-${build_arch}-iso/limine'
	iso := root + '/test.iso'
	if os.is_dir(cache) {
		os.mkdir_all(root + '/iso-build')!
		os.cp_all(cache, root + '/iso-build/limine', false)!
	}
	env[prefix + '_KERNEL'] = kernel.path
	env[prefix + '_INITRAMFS'] = archive
	env[prefix + '_ISO'] = iso
	env[prefix + '_ISO_BUILD_DIR'] = root + '/iso-build'
	env['VINIX_CMDLINE'] = ''
	checked([repo + '/build-support/build-${build_arch}-iso.sh'], env, 300)!
	isokernel := root + '/iso-kernel'
	checked(['xorriso', '-osirrox', 'on', '-indev', iso, '-extract', '/boot/vinix', isokernel], env, 60)!
	devcore.verify(devcore.Pin{isokernel, kernel.sha256})!
	os.rm(isokernel)!
	devcore.verify(kernel)!
	return pin(iso)!
}

fn wait_for(mut owner os.Process, serial string, marker string, seconds int) ! {
	deadline := time.sys_mono_now() + u64(seconds * time.second)
	for owner.is_alive() && time.sys_mono_now() < deadline {
		log := os.read_file(serial) or { '' }
		if log.contains('VINIX MANAGED SHARE FAIL') || log.contains('KERNEL PANIC') { break }
		if log.contains(marker) { return }
		time.sleep(100 * time.millisecond)
	}
	return error('missing ${marker}. Inspect ${serial} and the adjacent qemu.log')
}

fn run(architecture string, accelerator string, firmware string, kernel devcore.Pin, destination string) ! {
	devcore.verify(kernel)!
	devcore.fresh_directory(os.abs_path(destination))!
	root := os.real_path(destination)
	share := root + '/share'
	os.mkdir(share, mode: 0o700)!
	// The private parent keeps host permissions scoped to this qualification.
	os.chmod(share, 0o777)!
	fixture := share + '/share-proof.txt'
	os.write_file(fixture, original_text)!
	os.chmod(fixture, 0o666)!
	original := os.stat(fixture)!
	iso := image(root, architecture, kernel)!
	cli := root + '/vinix-vm'
	env := os.environ()
	checked([@VEXE, '-enable-globals', '-cc', 'cc', '-o', cli, os.join_path(os.dir(@FILE), 'vm.v')], env, 120)!
	config := vmcore.Config{
		architecture:     architecture
		accelerator:      accelerator
		memory_mib:       1024
		disk_size_mib:    128
		qemu:             pin(os.find_abs_path_of_executable('qemu-system-${architecture}')!)!
		qemu_img:         pin(os.find_abs_path_of_executable('qemu-img')!)!
		installer_iso:    iso
		firmware_code:    pin(os.join_path(firmware, 'edk2-${architecture}-code.fd'))!
		firmware_vars:    pin(os.join_path(firmware, if architecture == 'aarch64' {
			'edk2-arm-vars.fd'
		} else {
			'edk2-i386-vars.fd'
		}))!
		shared_directory: share
	}
	input := root + '/config.json'
	os.write_file(input, json2.encode(config, prettify: true) + '\n')!
	state := root + '/vm'
	checked([cli, 'init', input, state], env, 60)!
	mut owner := os.new_process(cli)
	owner.set_args(['start-install', state])
	owner.run()
	defer {
		if owner.is_alive() { owner.signal_term() }
		owner.wait()
		owner.close()
	}
	serial := state + '/serial.log'
	wait_for(mut owner, serial, 'VINIX MANAGED SHARE READY uid=1000 gid=1000 truncate=EROFS create=EROFS', 150)!
	if os.read_file(fixture)! != original_text { return error('guest changed the host proof file') }
	os.write_file(fixture, updated_text)!
	if os.stat(fixture)!.inode != original.inode {
		return error('host edit unexpectedly replaced the proof file')
	}
	wait_for(mut owner, serial, 'VINIX MANAGED SHARE PASS', 40)!
	checked([cli, 'stop', state], env, 15)!
	owner.wait()
	if owner.code != 0 || os.exists(share + '/guest-write.txt') || os.read_file(fixture)! != updated_text
		|| !os.read_file(serial)!.contains('VINIX MANAGED SHARE READBACK retained-fd') {
		return error('incorrect exit, readback or effects on the host export')
	}
	proof := Proof{
		architecture:    architecture
		accelerator:     accelerator
		kernel:          kernel
		fixture:         pin(root + '/rootfs/sbin/init')!
		serial:          pin(serial)!
		original_sha256: sha256.hexhash(original_text)
		updated_sha256:  sha256.hexhash(updated_text)
	}
	os.write_file(root + '/qualification.json', json2.encode(proof, prettify: true) + '\n')!
	println('Managed read-only 9p passed in an ordinary-account ${architecture} Vinix guest')
}

fn main() {
	args := os.args[1..]
	if args.len != 6 || args[0] !in ['aarch64', 'x86_64'] || args[1] !in ['hvf', 'tcg', 'kvm'] {
		eprintln('Usage: qualify-vinix-share ARCH ACCEL FIRMWARE-DIR KERNEL KERNEL-SHA256 FRESH-DIR')
		exit(2)
	}
	run(args[0], args[1], args[2], devcore.Pin{os.real_path(args[3]), args[4]}, args[5]) or {
		eprintln(err)
		exit(1)
	}
}
