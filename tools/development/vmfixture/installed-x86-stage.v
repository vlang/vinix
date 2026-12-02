// SPDX-License-Identifier: GPL-2.0-or-later
module main

import json2
import os
import tools.development.devcore
import tools.development.vmcore

const usage = 'Usage: installed-x86-stage VERIFIED_APKS APK_TREE_SHA256 ALPINE_VIRT_ISO ISO_SHA256 OVMF_CODE CODE_SHA256 OVMF_VARS VARS_SHA256 NEW_STATE [--early-console [--debug-init]]'

fn checked(args []string, log string) ! {
	result := os.exec(args)
	os.write_file(log, result.output)!
	if result.exit_code != 0 { return error('${args[0]} returned ${result.exit_code}. See ${log}') }
}

fn copy_runtime(packages string, source string, target string) ! {
	if os.is_dir(source) && !os.is_link(source) {
		os.mkdir(target, mode: 0o755)!
		for name in os.ls(source)! {
			copy_runtime(packages, source + '/' + name, target + '/' + name)!
		}
		return
	}
	// Materialize library aliases for Vinix's loader.
	file := if os.is_link(source) {
		link := os.readlink(source)!
		os.real_path(if link.starts_with('/') {
			packages + link
		} else {
			os.dir(source) + '/' + link
		})
	} else {
		source
	}
	if !file.starts_with(packages + '/') || !os.is_file(file) {
		return error('unsupported runtime entry ${source}')
	}
	os.cp(file, target)!
	os.chmod(target, int(os.stat(file)!.mode & 0o755))!
}

fn stage(args []string) ! {
	if args.len < 9 || args[9..] !in [[]string{}, ['--early-console'],
		['--early-console', '--debug-init']] {
		return error(usage)
	}
	apks := devcore.Pin{os.real_path(args[0]), args[1]}
	alpine := devcore.Pin{os.real_path(args[2]), args[3]}
	code := devcore.Pin{os.real_path(args[4]), args[5]}
	vars := devcore.Pin{os.real_path(args[6]), args[7]}
	for pin in [apks, alpine, code, vars] { devcore.verify(pin)! }
	state := os.abs_path(args[8])
	devcore.fresh_directory(state)!
	root := state + '/rootfs'
	for path in ['/dev', '/etc', '/home/developer', '/opt/qemu', '/proc', '/run', '/sbin', '/sys',
		'/tmp', '/usr/bin', '/usr/share'] {
		os.mkdir_all(root + path)!
	}
	packages := state + '/packages'
	os.mkdir(packages)!
	mut names := os.ls(apks.path)!
	names.sort()
	for name in names {
		if !name.ends_with('.apk') || !os.is_file(apks.path + '/' + name) {
			return error('expected only verified Alpine APKs in ${apks.path}')
		}
		checked(['bsdtar', '--no-same-owner', '-xpf', apks.path + '/' + name, '-C', packages],
			state + '/extract-${name}.log')!
	}
	package_root := os.real_path(packages)
	for path in ['/lib', '/usr/lib', '/usr/bin/qemu-img'] {
		copy_runtime(package_root, package_root + path, root + path)!
	}
	// QEMU resolves its configured module and data paths into this bundle
	// when its executable has been moved to the privately approved directory.
	bundle := root + '/opt/qemu/qemu-bundle/usr'
	os.mkdir_all(bundle + '/lib')!
	os.mkdir_all(bundle + '/share')!
	copy_runtime(package_root, package_root + '/usr/lib/qemu', bundle + '/lib/qemu')!
	copy_runtime(package_root, package_root + '/usr/share/qemu', bundle + '/share/qemu')!
	qemu_path := '/opt/qemu/qemu-system-x86_64'
	image_path := '/usr/bin/qemu-img'
	copy_runtime(package_root, package_root + '/usr/bin/qemu-system-x86_64', root + qemu_path)!
	for index, pin in [code, vars] {
		name := if index == 0 { '/opt/code.fd' } else { '/opt/vars.fd' }
		os.cp(pin.path, root + name)!
		os.chmod(root + name, 0o644)!
	}
	// Native x86 installer media needs an explicit serial console under UEFI.
	grub := state + '/grub.cfg'
	kernel_log := if args.len >= 10 { 'earlycon=uart8250,io,0x3f8,115200n8' } else { 'quiet' }
	discovery := if args.len == 11 { ' debug_init' } else { '' }
	os.write_file(grub, 'serial --unit=0 --speed=115200\nterminal_input serial\nterminal_output serial\nset timeout=0\nmenuentry "Alpine virt" {\n linux /boot/vmlinuz-virt modules=loop,squashfs,sd-mod,sr_mod,virtio_blk,virtio_scsi console=ttyS0,115200 ${kernel_log}${discovery}\n initrd /boot/initramfs-virt\n}\n')!
	iso := '/opt/installer.iso'
	checked(['xorriso', '-return_with', 'FAILURE', '32', '-indev', alpine.path, '-outdev', root + iso,
		'-map', grub, '/boot/grub/grub.cfg', '-boot_image', 'any', 'replay'],
		state + '/media.log')!
	os.chmod(root + iso, 0o644)!
	config := vmcore.Config{
		architecture:   'x86_64'
		memory_mib:     384
		cpus:           1
		qemu:           devcore.Pin{qemu_path, devcore.file_hash(root + qemu_path)!}
		qemu_img:       devcore.Pin{image_path, devcore.file_hash(root + image_path)!}
		disk_size_mib:  64
		installer_iso:  devcore.Pin{iso, devcore.file_hash(root + iso)!}
		firmware_code:  devcore.Pin{'/opt/code.fd', code.sha256}
		firmware_vars:  devcore.Pin{'/opt/vars.fd', vars.sha256}
		jit:            true
		serial_console: true
	}
	os.write_file(root + '/opt/vm.json', json2.encode(config, prettify: true) + '\n')!
	os.write_file(state + '/inputs.json', json2.encode([apks, alpine, code, vars], prettify: true) + '\n')!
	println(devcore.tree_hash(root)!)
}

fn main() {
	stage(os.args[1..]) or {
		eprintln(err)
		exit(1)
	}
}
