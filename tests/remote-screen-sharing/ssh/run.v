// SPDX-License-Identifier: GPL-2.0-or-later
module main

import hwhost
import os

fn run() ! {
	if os.args.len != 5 || os.args[1] !in ['aarch64', 'x86_64'] {
		return error('Usage: run aarch64|x86_64 KERNEL NETWORK_AND_ACCOUNT_ROOT NEW_STATE_DIR')
	}
	root := hwhost.find_root(@FILE)!
	arch := os.args[1]
	host := hwhost.find_host(root, arch, '')!
	kernel := os.abs_path(os.args[2])
	input := os.abs_path(os.args[3])
	state := os.abs_path(os.args[4])
	for file in ['/bin/busybox', '/usr/bin/ssh', '/usr/bin/ssh-keygen', '/usr/sbin/sshd',
		'/usr/bin/vinix-auth', '/usr/sbin/vinix-account', '/usr/bin/curl'] {
		if !os.is_executable(input + file) {
			return error('missing executable in input root: ${file}')
		}
	}
	if !os.is_file(kernel) { return error('no kernel at ${kernel}') }
	os.mkdir(state, mode: 0o700)!
	stage := state + '/stage'
	os.mkdir(stage)!
	hwhost.run_tool(['cp', '-Rp', input + '/.', stage], {}, state + '/stage.log', 120)!
	// A typical staged root points /sbin/init at BusyBox. Do not replace BusyBox
	// when hwhost installs the fixture as init.
	if os.is_link(stage + '/sbin/init') || os.exists(stage + '/sbin/init') {
		os.rm(stage + '/sbin/init')!
	}
	os.chmod(stage + '/etc/shadow', 0o600)!
	guest := hwhost.build_program_with_flags(host, os.join_path(os.dir(@FILE), 'guest'),
		state + '/guest', 'init', ['.'], ['-enable-globals', '-manualfree'])!
	outcome := hwhost.run_scenario(host, hwhost.Scenario{
		name:      'screen-sharing-ssh'
		about:     'OpenSSH stream-local forwarding to an ordinary account RFB session'
		arches:    [arch]
		required:  ['HWTEST START screen-sharing-ssh', 'failed: Permission denied',
			'HWTEST INFO screen-sharing-ssh other account refused',
			'HWTEST INFO screen-sharing-ssh viewer silent before consent',
			'HWTEST INFO screen-sharing-ssh framebuffer and control verified',
			'HWTEST INFO screen-sharing-ssh selected file downloaded once through OpenSSH',
			'screen-share-upload port -2 failed: Permission denied',
			'HWTEST INFO screen-sharing-ssh uploaded file saved only after local approval',
			'HWTEST INFO screen-sharing-ssh consent revoked and viewer disconnected',
			'HWTEST PASS screen-sharing-ssh']
		forbidden: ['HWTEST FAIL screen-sharing-ssh']
		ending:    .running
	}, hwhost.Run{
		kernel:  kernel
		guest:   guest
		extras:  stage
		state:   state + '/boot'
		timeout: 180
		keep:    true
	})
	if !outcome.passed { return error('${outcome.reason}\n${outcome.tail.join('\n')}') }
	println('HWTEST PASS screen-sharing-ssh (${arch}). Evidence in ${outcome.state}')
}

fn main() {
	run() or {
		eprintln(err)
		exit(1)
	}
}
