// SPDX-License-Identifier: GPL-2.0-or-later
module main

import guesthost
import json2
import os
import tools.development.devcore

fn run_ssh_guest() !int {
	if os.args.len != 8 || os.args[1] !in ['aarch64', 'x86_64'] {
		return error('usage: ssh-main.v ARCH KERNEL-DIR BASE-ROOT NETWORK-ROOT ACCOUNT-ROOT GUEST-INIT NEW-STATE')
	}
	arch := os.args[1]
	kernel := os.real_path(os.args[2])
	base := os.real_path(os.args[3])
	network := os.real_path(os.args[4])
	accounts := os.real_path(os.args[5])
	init := os.real_path(os.args[6])
	requested := os.abs_path(os.args[7])
	state := os.real_path(os.dir(requested)) + '/' + os.base(requested)
	for directory in [kernel, base, network, accounts] {
		if state == directory || state.starts_with(directory + '/') {
			return error('guest state must be outside the input trees')
		}
	}
	kernel_hash := devcore.file_hash(kernel + '/bin/vinix')!
	init_hash := devcore.file_hash(init)!
	os.mkdir(state, mode: 0o700)!
	root := state + '/rootfs'
	os.mkdir(root)!
	result := os.exec(['cp', '-RPp', network + '/.', root])
	if result.exit_code != 0 {
		return error('cannot copy the network tools layer: ' + result.output)
	}
	for directory in ['bin', 'etc', 'lib', 'home', 'run', 'root', 'tmp'] {
		os.mkdir_all(root + '/' + directory)!
	}
	os.chmod(root + '/root', 0o700)!
	os.chmod(root + '/tmp', 0o1777)!
	for path in ['bin/busybox', 'etc/passwd', 'etc/group', 'etc/shadow'] {
		os.cp(base + '/' + path, root + '/' + path)!
	}
	os.chmod(root + '/etc/shadow', 0o600)!
	os.symlink('busybox', root + '/bin/sh')!
	for path in ['usr/bin/vinix-auth', 'usr/sbin/vinix-authd', 'usr/sbin/vinix-account'] {
		os.cp(accounts + '/' + path, root + '/' + path)!
	}
	archive := guesthost.image(init, state)!
	launch := guesthost.launch(init, archive, state, kernel, arch, true)!
	status := guesthost.boot(launch.command, launch.env, state, ['VINIX SSH DEVELOPMENT: PASS',
		'VINIX SSH SERVER: PASS'], ['VINIX SSH SERVER: FAIL:', 'KERNEL PANIC'], 240, true)!
	if devcore.file_hash(kernel + '/bin/vinix')! != kernel_hash || devcore.file_hash(init)! != init_hash {
		return error('guest kernel or fixture changed during qualification')
	}
	os.write_file(state + '/receipt.json', json2.encode({
		'architecture':   arch
		'kernel_sha256':  kernel_hash
		'fixture_sha256': init_hash
		'archive_sha256': devcore.file_hash(archive)!
		'iso_sha256':     devcore.file_hash(state + '/test.iso')!
		'serial_sha256':  devcore.file_hash(state + '/serial.log')!
		'result':         if status == 0 { 'passed' } else { 'failed' }
	}, prettify: true) + '\n')!
	return status
}

fn main() {
	exit(run_ssh_guest() or {
		eprintln(err)
		1
	})
}
