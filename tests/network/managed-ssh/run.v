// SPDX-License-Identifier: GPL-2.0-or-later
module main

import hwhost
import os

fn run() ! {
	if os.args.len != 5 || os.args[1] !in ['aarch64', 'x86_64'] {
		return error('usage: run aarch64|x86_64 KERNEL PACKAGED_NETWORK_ROOT NEW_STATE_DIR')
	}
	root := hwhost.find_root(@FILE)!
	arch := os.args[1]
	host := hwhost.find_host(root, arch, '')!
	kernel, input, state := os.abs_path(os.args[2]), os.abs_path(os.args[3]), os.abs_path(os.args[4])
	os.mkdir(state, mode: 0o700)!
	stage := state + '/stage'
	for directory in ['bin', 'etc/pam.d', 'etc/ssh/sshd_config.d', 'home', 'lib', 'run', 'usr/bin',
		'usr/lib/security', 'usr/lib/ssh', 'usr/sbin', 'usr/share/vinix/actions', 'var/empty', 'var/log'] {
		os.mkdir_all(stage + '/' + directory)!
	}
	for path in ['bin/busybox', 'etc/passwd', 'etc/group', 'etc/shadow', 'lib/ld-musl-${arch}.so.1',
		'usr/lib/libcrypto.so.3', 'usr/lib/libpam.so.0', 'usr/lib/libz.so.1',
		'usr/lib/security/pam_exec.so', 'usr/lib/security/pam_nologin.so', 'usr/lib/security/pam_permit.so',
		'usr/lib/ssh/sshd-session.pam', 'usr/bin/ssh', 'usr/bin/ssh-keygen', 'usr/sbin/sshd.pam'] {
		os.cp(input + '/' + path, stage + '/' + path)!
	}
	os.cp(root + '/build-support/sshd/vinix.conf', stage + '/etc/ssh/sshd_config.d/90-vinix.conf')!
	os.cp(root + '/build-support/sshd/vinix-sshd.pam', stage + '/etc/pam.d/vinix-sshd')!
	os.symlink('/bin/busybox', stage + '/bin/sh')!
	os.symlink('sshd.pam', stage + '/usr/sbin/sshd')!
	os.symlink('ld-musl-${arch}.so.1', stage + '/lib/libc.musl-${arch}.so.1')!
	os.chmod(stage + '/etc/shadow', 0o600)!
	for name in ['status', 'status-json', 'check', 'start', 'stop', 'reload', 'enable', 'disable'] {
		action := 'system-ssh-${name}'
		os.cp(root + '/tools/accounts/actions/' + action, stage + '/usr/share/vinix/actions/' + action)!
	}
	for name in ['account', 'auth', 'authd', 'admin', 'system'] {
		binary := hwhost.build_program_with_flags(host, root + '/tools/accounts/${name}.v', state + '/guest',
			'vinix-${name}', ['.', 'tools/accounts'], ['-manualfree', '-enable-globals'])!
		directory := if name in ['admin', 'auth'] { 'bin' } else { 'sbin' }
		os.cp(binary, stage + '/usr/${directory}/vinix-${name}')!
	}
	diagnostics := hwhost.build_program_with_flags(host, root + '/desktop/services/diagnostics',
		state + '/guest', 'vinix-diagnostics', ['.'], ['-manualfree'])!
	os.cp(diagnostics, stage + '/usr/bin/vinix-diagnostics')!
	guest := hwhost.build_program(host, os.dir(@FILE) + '/guest', state + '/guest', 'init', ['.'])!
	disk := state + '/ext2.seed'
	features := 'filetype,sparse_super,^has_journal,^resize_inode,^dir_index,^extent,^64bit,^metadata_csum'
	format_disk := ['mke2fs', '-q', '-F', '-t', 'ext2', '-b', '4096', '-I', '128', '-O', features, disk]
	for argv in [['truncate', '-s', '32M', disk], format_disk] {
		result := os.exec(argv)
		if result.exit_code != 0 { return error(result.output) }
	}
	outcome := hwhost.run_scenario(host, hwhost.Scenario{
		name:      'managed-ssh'
		about:     'Administrator-authenticated OpenSSH lifecycle and private system diagnostics'
		arches:    [arch]
		disks:     [hwhost.Disk{name: 'ssh-state.img', size_mib: 32, image: disk}]
		qemu_aarch64: ['-drive', 'if=none,format=raw,file={state}/ssh-state.img,id=state',
			'-device', 'virtio-blk-device,drive=state']
		qemu_x86_64: ['-drive', 'if=ide,format=raw,file={state}/ssh-state.img']
		required:  ['HWTEST START managed-ssh', 'SSH preflight verified without changing listener or profile',
			'Delayed OpenSSH startup refused the occupied port and ignored the unrelated notification',
			'OpenSSH readiness covered both IPv4 and IPv6 listeners',
			'SSH preflight journal recorded fixed outcomes and aggregate counts',
			'SSH reload preserved an authenticated session',
			'SSH persistence saved before reboot', 'SSH persistence kept the identity and settings after reboot',
			'SSH status JSON returned exact output over a pinned login',
			'SSH status JSON verified listener and profile across reboot',
			'HWTEST PASS managed-ssh']
		forbidden: ['HWTEST FAIL managed-ssh']
		reboots: [hwhost.Reboot{}]
		ending:    .running
	}, hwhost.Run{
		kernel:  kernel
		guest:   guest
		extras:  stage
		state:   state + '/boot'
		// Both TCG boots share this deadline, including firmware and initramfs startup.
		timeout: if arch == 'x86_64' { 300 } else { 120 }
	})
	if !outcome.passed { return error('${outcome.reason}\n${outcome.tail.join('\n')}') }
	println('HWTEST PASS managed-ssh (${arch}). Evidence in ${outcome.state}')
}

fn main() {
	run() or {
		eprintln(err)
		exit(1)
	}
}
