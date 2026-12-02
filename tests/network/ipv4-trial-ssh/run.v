// SPDX-License-Identifier: GPL-2.0-or-later
module main

import crypto.sha256
import hwhost
import json2
import os
import time
import tools.sourcecommand

const fixture_user = 'trial-admin'
const password = 'disposable QEMU trial administrator'
const original = '10.0.2.6'
const candidate = '10.0.2.22'
const suffix = '/24,10.0.2.2'
const admin = ['/usr/bin/vinix-admin', 'network']

fn capture(argv []string, timeout f64) !sourcecommand.Output {
	return sourcecommand.capture(argv, os.environ(), timeout, 8192, hwhost.interrupted)
}

fn require_success(result sourcecommand.Output) !string {
	if result.status != 0 {
		return error('command failed (${result.status}): ${result.stdout}${result.stderr}')
	}
	return result.stdout
}

fn copy_input(root string, stage string, path string) ! {
	target := stage + '/' + path
	os.mkdir_all(os.dir(target))!
	os.cp(os.real_path(root + '/' + path), target)!
}

fn prepare(host hwhost.Host, input string, trial string, state string) !(string, string) {
	stage := state + '/stage'
	for directory in ['etc/vinix', 'home', 'root', 'run', 'usr/share/vinix/actions', 'var/empty',
		'var/log/vinix'] {
		os.mkdir_all(stage + '/' + directory)!
	}
	for path in ['bin/busybox', 'etc/passwd', 'etc/group', 'etc/shadow', 'usr/sbin/sshd.pam',
		'usr/lib/ssh/sshd-session.pam', 'usr/lib/libcrypto.so.3', 'usr/lib/libpam.so.0',
		'usr/lib/libz.so.1', 'usr/lib/security/pam_exec.so', 'usr/lib/security/pam_nologin.so',
		'usr/lib/security/pam_permit.so', 'lib/ld-musl-${host.arch}.so.1'] {
		copy_input(input, stage, path)!
	}
	for binary in ['program-0/vinix-admin', 'program-5/vinix-authd', 'program-6/vinix-account',
		'program-8/vinix-system', 'program-9/vinix-auth'] {
		name := os.file_name(binary)
		directory := if name in ['vinix-admin', 'vinix-auth'] { 'bin' } else { 'sbin' }
		os.mkdir_all(stage + '/usr/' + directory)!
		os.cp(trial + '/' + binary, stage + '/usr/' + directory + '/' + name)!
	}
	for action in ['network-ipv4-profile-trial', 'network-ipv4-profile-trial-status',
		'network-ipv4-profile-confirm'] {
		os.cp(host.root + '/tools/accounts/actions/' + action,
			stage + '/usr/share/vinix/actions/' + action)!
	}
	os.symlink('/bin/busybox', stage + '/bin/sh')!
	os.symlink('sshd.pam', stage + '/usr/sbin/sshd')!
	os.symlink('ld-musl-${host.arch}.so.1', stage + '/lib/libc.musl-${host.arch}.so.1')!
	os.chmod(stage + '/etc/shadow', 0o600)!
	os.write_file(stage + '/etc/vinix/auth.conf', 'scrypt_ln = 10\n')!
	os.mkdir_all(stage + '/etc/pam.d')!
	os.cp(host.root + '/build-support/sshd/vinix-sshd.pam', stage + '/etc/pam.d/vinix-sshd')!
	os.mkdir_all(stage + '/etc/ssh')!
	os.write_file(stage + '/etc/ssh/sshd_config', 'UsePAM yes\nPAMServiceName vinix-sshd\n' +
		'PasswordAuthentication no\nKbdInteractiveAuthentication no\nPermitRootLogin no\n' +
		'AllowUsers ${fixture_user}\nDisableForwarding yes\nPerSourcePenalties no\n')!
	os.write_file(stage + '/root/fixture-password', password + '\n')!
	os.chmod(stage + '/root/fixture-password', 0o600)!
	os.cp(state + '/client.pub', stage + '/root/fixture-client.pub')!
	host_key := stage + '/etc/ssh/fixture-host'
	require_success(capture(['ssh-keygen', '-q', '-t', 'ed25519', '-N', '', '-f', host_key],
		5)!)!
	key := os.read_file(host_key + '.pub')!.fields()
	if key.len < 2 || key[0] != 'ssh-ed25519' { return error('invalid fixture host key') }
	os.write_file(state + '/known_hosts', 'ipv4-trial ${key[0]} ${key[1]}\n')!
	guest := hwhost.build_program(host, os.dir(@FILE) + '/guest', state + '/guest', 'init', [])!
	return guest, stage
}

fn start_vm(host hwhost.Host, media []string, state string, ports []int) !hwhost.Child {
	mut argv := [host.qemu]
	argv << if host.arch == 'aarch64' {
		['-machine', 'virt,gic-version=3', '-device', 'ramfb']
	} else {
		['-machine', 'q35,smm=off']
	}
	argv << host.accelerator()
	argv << ['-m', '512', '-smp', '2', '-nic', 'none', '-no-reboot', '-display', 'none', '-monitor',
		'none', '-serial', 'file:${state}/serial.log']
	argv << if host.arch == 'aarch64' {
		['-device', 'virtio-net-device,netdev=trial']
	} else {
		['-device', 'e1000,netdev=trial']
	}
	argv << ['-netdev',
		'user,id=trial,restrict=on,hostfwd=tcp:127.0.0.1:${ports[0]}-${original}:22222,hostfwd=tcp:127.0.0.1:${ports[1]}-${candidate}:22222']
	argv << media
	os.write_file(state + '/qemu.argv.json', json2.encode(argv) + '\n')!
	return hwhost.start_child(argv, {}, state + '/qemu.log')
}

fn wait_serial(mut vm hwhost.Child, state string, marker string) ! {
	deadline := hwhost.now_ms() + 60_000
	for hwhost.now_ms() < deadline && !hwhost.interrupted() && !vm.poll() {
		text := os.read_file(state + '/serial.log') or { '' }
		if text.contains('IPV4 SSH FAIL') { break }
		if text.contains(marker) { return }
		time.sleep(100 * time.millisecond)
	}
	return error('guest did not reach ${marker}\n' + hwhost.log_tail(state + '/serial.log', 20) +
		'\n' + hwhost.log_tail(state + '/qemu.log', 10))
}

fn remote(state string, port int, command []string, privileged bool) !sourcecommand.Output {
	argv := ['ssh', '-F', '/dev/null', '-o', 'BatchMode=yes', '-o', 'StrictHostKeyChecking=yes',
		'-o', 'HostKeyAlias=ipv4-trial', '-o', 'UserKnownHostsFile="${state}/known_hosts"', '-o',
		'GlobalKnownHostsFile=none', '-o', 'HostKeyAlgorithms=ssh-ed25519', '-o', 'IdentityAgent=none',
		'-o', 'IdentitiesOnly=yes', '-o', 'ControlPath=none', '-o', 'ConnectTimeout=2', '-i',
		state + '/client', '-p', port.str(), '-T', fixture_user + '@127.0.0.1', ...command]
	result := if privileged {
		mut input := os.open(state + '/password')!
		defer { input.close() }
		sourcecommand.capture_input(argv, os.environ(), input.fd, 8, 8192)!
	} else {
		capture(argv, 5)!
	}
	if result.stdout.contains(password) || result.stderr.contains(password) {
		return error('the remote command exposed its authorization input')
	}
	mut log := os.open_append(state + '/ssh.log')!
	defer { log.close() }
	log.writeln('port ${port}, ${command.join(' ')}, status ${result.status}\n${result.stdout}${result.stderr}')!
	return result
}

fn ssh_transport_error(status int) bool {
	// Darwin can sign-extend OpenSSH's 255 before waitid returns it.
	$if macos {
		if status == 0xffffff { return true }
	}
	return status == 255
}

fn require_login(state string, port int, address string) !int {
	deadline := hwhost.now_ms() + 12_000
	for hwhost.now_ms() < deadline && !hwhost.interrupted() {
		result := remote(state, port, ['printf', "'%s\\n'", '"$SSH_CONNECTION";', '/bin/busybox',
			'id', '-u;', ...admin, 'ipv4-profile'], false)!
		if result.status == 0 {
			lines := result.stdout.split_into_lines()
			if lines.len >= 2 {
				fields := lines[0].fields()
				uid := lines[1].int()
				if fields.len == 4 && fields[2] == address && uid >= 1000
					&& result.stdout.contains('address\t${address}/24\ngateway\t10.0.2.2\n') {
					return uid
				}
			}
			return error('SSH did not report the expected guest destination, account and profile')
		}
		if !ssh_transport_error(result.status) || result.stderr.contains('Host key verification failed')
			|| result.stderr.contains('Permission denied') {
			return error('pinned SSH login failed: ${result.stderr}')
		}
		time.sleep(100 * time.millisecond)
	}
	return error('SSH did not become available at guest address ${address}')
}

fn review(state string, port int, profile string) !string {
	output := require_success(remote(state, port, [...admin, 'ipv4-profile-review', profile], false)!)!
	for line in output.split_into_lines() {
		for prefix in ['fingerprint\t', 'fingerprint '] {
			if line.starts_with(prefix) {
				digest := line[prefix.len..]
				if digest.len == 64 && digest.bytes().all((it >= `0` && it <= `9`) || (it >= `a` && it <= `f`)) {
					return digest
				}
			}
		}
	}
	return error('missing review fingerprint: ${output}')
}

fn trial_at(state string, port int, profile string, seconds int) !string {
	digest := review(state, port, profile)!
	result := remote(state, port, [...admin, 'ipv4-profile-trial', digest, profile, seconds.str()],
		true)!
	// A source address change may close SSH before the success line arrives.
	// The subsequent login and guest audit prove that apply succeeded.
	if !ssh_transport_error(result.status) || (!result.stderr.contains('closed by remote host')
		&& !result.stderr.contains('Connection reset by peer')) {
		require_success(result)!
	}
	return digest
}

fn run() ! {
	if os.args.len != 8 || os.args[1] !in ['aarch64', 'x86_64'] {
		return error('usage: run ARCH KERNEL PACKAGED_SSH_ROOT TRIAL_ELF_BUILD NEW_STATE ORIGINAL_PORT CANDIDATE_PORT')
	}
	host := hwhost.find_host(hwhost.find_root(@FILE)!, os.args[1], '')!
	kernel, input, trial, state := os.abs_path(os.args[2]), os.abs_path(os.args[3]), os.abs_path(os.args[4]), os.abs_path(os.args[5])
	ports := os.args[6..].map(it.int())
	if !os.is_file(kernel) || ports[0] == ports[1] || ports.any(it < 1024 || it > 65535) {
		return error('provide a kernel and two distinct unprivileged loopback ports')
	}
	os.mkdir(state, mode: 0o700)!
	hwhost.watch_interrupts()
	require_success(capture(['ssh-keygen', '-q', '-t', 'ed25519', '-N', '', '-f', state + '/client'],
		5)!)!
	defer { os.rm(state + '/client') or {} }
	os.write_file(state + '/password', password + '\n')!
	defer { os.rm(state + '/password') or {} }
	os.chmod(state + '/password', 0o600)!
	os.write_file(state + '/kernel.sha256', sha256.sum(os.read_bytes(kernel)!).hex() + '  ' + kernel + '\n')!
	guest, stage := prepare(host, input, trial, state)!
	initramfs := hwhost.build_initramfs(guest, 'ipv4-trial-ssh', state, stage)!
	media := hwhost.boot_media(host, kernel, initramfs, 'vinix.ipv4=${original}${suffix}', state)!
	mut vm := start_vm(host, media, state, ports)!
	defer { vm.stop() }
	wait_serial(mut vm, state, 'IPV4 SSH READY')!
	uid := require_login(state, ports[0], original)!
	fingerprint := trial_at(state, ports[0], candidate + suffix, 35)!
	if require_login(state, ports[1], candidate)! != uid {
		return error('changed SSH account after apply')
	}
	without_auth := remote(state, ports[1],
		['/usr/sbin/vinix-system', 'ipv4', 'profile-trial-status'], false)!
	if without_auth.status != 1 || !without_auth.stderr.contains('only root')
		|| without_auth.stdout.contains(fingerprint) || without_auth.stderr.contains(fingerprint) {
		return error('direct trial status did not enforce administrator authorization')
	}
	status := require_success(remote(state, ports[1], [...admin, 'ipv4-profile-trial-status'], true)!)!
	lines := status.split_into_lines()
	if lines.len != 3 || lines[0] != 'state\tactive'
		|| lines[2] != 'fingerprint\t' + fingerprint {
		return error('candidate connection could not recover the active trial status')
	}
	remaining := lines[1].all_after('remaining-seconds\t').int()
	if remaining <= 0 || remaining > 35 || lines[1] != 'remaining-seconds\t${remaining}' {
		return error('candidate connection got an invalid confirmation window')
	}
	recovered := lines[2].all_after('fingerprint\t')
	require_success(remote(state, ports[1], [...admin, 'ipv4-profile-confirm', recovered], true)!)!
	wait_serial(mut vm, state, 'IPV4 SSH CONFIRMED')!
	if require_login(state, ports[1], candidate)! != uid {
		return error('unexpected confirmed SSH account')
	}
	trial_at(state, ports[1], original + suffix, 10)!
	if require_login(state, ports[0], original)! != uid {
		return error('unconfirmed candidate was not reachable')
	}
	wait_serial(mut vm, state, 'IPV4 SSH RESTORED')!
	if require_login(state, ports[1], candidate)! != uid {
		return error('rollback did not restore the prior SSH account')
	}
	inactive := require_success(remote(state, ports[1], [...admin, 'ipv4-profile-trial-status'], true)!)!
	if inactive != 'state\tinactive\n' { return error('rollback left a trial available for confirmation') }
	require_success(remote(state, ports[1], ['/bin/busybox', 'touch',
		'/home/' + fixture_user + '/finish'], false)!)!
	wait_serial(mut vm, state, 'IPV4 SSH PASS')!
	println('IPV4 SSH PASS (${host.arch}). Evidence in ${state}')
}

fn main() {
	run() or {
		eprintln(err)
		exit(1)
	}
}
