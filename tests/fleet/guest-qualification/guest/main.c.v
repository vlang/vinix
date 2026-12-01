// SPDX-License-Identifier: GPL-2.0-or-later
module main

import json2
import os
import time
import tools.packages.pkgprotocol

#include <fcntl.h>
#include <unistd.h>

fn C.dup2(int, int) int

const user = 'fleet-admin'
const account = '/usr/sbin/vinix-account'
const package_tool = '/usr/bin/vinix-package'
const auth_socket = '/run/vinix/auth.sock'
const home = '/home/fleet-admin'

fn checked(argv []string, input string) !string {
	mut command := os.new_process(argv[0])
	defer { command.close() }
	command.set_args(argv[1..])
	command.set_stdin_path(if input == '' { '/dev/null' } else { input })
	command.set_redirect_stdio_merged()
	command.run()
	output := command.stdout_slurp()
	command.wait()
	if command.code != 0 {
		return error('${argv[0]} ${argv[1]} failed (${command.code}): ${output}')
	}
	return output
}

fn start(argv []string) &os.Process {
	mut child := os.new_process(argv[0])
	child.set_args(argv[1..])
	child.set_stdin_path('/dev/null')
	child.run()
	return child
}

fn stop(mut child os.Process) {
	if child.is_alive() { child.signal_term() }
	child.wait()
	child.close()
}

fn wait_path(path string, seconds int, mut child os.Process) ! {
	deadline := time.sys_mono_now() + seconds * time.second
	for time.sys_mono_now() < deadline && child.is_alive() {
		if os.exists(path) { return }
		time.sleep(100 * time.millisecond)
	}
	return error('timed out or daemon exited while waiting for ${path}')
}

fn setup_account() !u32 {
	checked([account, 'init'], '')!
	password := '/root/fleet-fixture/password'
	checked([account, 'add', user, 'Fleet fixture administrator', 'admin'], password)!
	os.rm(password)!
	uid := checked(['/bin/busybox', 'id', '-u', user], '')!.trim_space().u32()
	if uid < 1000 { return error('fixture SSH account requires an ordinary UID') }
	ssh_directory := home + '/.ssh'
	os.mkdir(ssh_directory, mode: 0o700)!
	os.chown(ssh_directory, int(uid), int(uid))!
	authorized_keys := ssh_directory + '/authorized_keys'
	os.cp('/root/fleet-fixture/client.pub', authorized_keys)!
	os.chmod(authorized_keys, 0o600)!
	os.chown(authorized_keys, int(uid), int(uid))!
	os.mkdir_all('/run/user')!
	runtime := '/run/user/${uid}'
	os.mkdir(runtime, mode: 0o700)!
	os.chown(runtime, int(uid), int(uid))!
	return uid
}

fn setup_packages() ! {
	checked([package_tool, 'update'], '')!
	checked([package_tool, 'install', 'fleet-baseline'], '')!
	mut state := pkgprotocol.decode_deployment_document(checked([package_tool, 'deployment-snapshot'], '')!)!
	defer { state.close() }
	if state.packages != ['fleet-baseline'] || state.locked.len != 1 {
		return error('invalid initial package state')
	}
}

fn verify_packages(uid u32) ! {
	mut state := pkgprotocol.decode_deployment_document(checked([package_tool, 'deployment-snapshot'], '')!)!
	defer { state.close() }
	if state.packages != ['fleet-baseline', 'fleet-editor'] || state.locked.len != 2
		|| state.locked.any(it.version != '1.0.0' || it.repository != 'fleet-fixture') {
		return error('additions did not preserve the unrelated installed baseline')
	}
	checked([package_tool, 'verify'], '')!
	audit := os.read_file('/var/log/vinix/auth.log')!
	if audit.count('uid=${uid} run packages-change as ${user}: exit 0') < 1 {
		return error('missing package administration audit for the logged-in UID')
	}
	println('FLEET PACKAGE ${json2.encode(state.packages)}')
	println('FLEET AUDIT uid=${uid} packages-change exit 0')
}

fn qualify() ! {
	os.chmod('/root', 0o700)!
	os.chmod('/etc/shadow', 0o600)!
	uid := setup_account()!
	setup_packages()!
	checked(['/bin/busybox', 'ip', 'link', 'set', 'lo', 'up'], '')!
	mut authd := start(['/usr/sbin/vinix-authd'])
	defer { stop(mut authd) }
	wait_path(auth_socket, 5, mut authd)!
	key_path := '/etc/ssh/ssh_host_fleet_key'
	os.chmod(key_path, 0o600)!
	// The kernel configures the guest NIC by DHCP. QEMU only exposes the
	// listener through the loopback forward on its isolated network.
	options := ['-4', '-p', '22222', '-o', 'ListenAddress=0.0.0.0', '-o',
		'HostKeyAlgorithms=ssh-ed25519', '-o', 'PerSourcePenalties=no', '-h', key_path]
	config := checked(['/usr/sbin/sshd', '-T', '-C', 'user=${user},host=localhost,addr=10.0.2.2',
		...options], '')!.split_into_lines()
	for expected in ['usepam yes', 'pamservicename vinix-sshd', 'passwordauthentication no',
		'permitrootlogin no', 'allowtcpforwarding no', 'allowstreamlocalforwarding no',
		'subsystem sftp internal-sftp'] {
		if expected !in config { return error('missing OpenSSH fixture setting ${expected}') }
	}
	mut sshd := start(['/usr/sbin/sshd', '-D', '-e', ...options])
	defer { stop(mut sshd) }
	wait_path(home + '/finish', 180, mut sshd)!
	verify_packages(uid)!
}

fn main() {
	$if amd64 {
		fd := C.open(c'/dev/com1', C.O_WRONLY)
		if fd >= 0 {
			C.dup2(fd, 1)
			C.dup2(fd, 2)
			if fd > 2 { C.close(fd) }
		}
	}
	println('HWTEST START fleet-packaged-ssh')
	flush_stdout()
	qualify() or {
		eprintln(err)
		println('HWTEST FAIL fleet-packaged-ssh')
		flush_stdout()
		return
	}
	println('HWTEST PASS fleet-packaged-ssh')
	flush_stdout()
	for { time.sleep(time.second) }
}
