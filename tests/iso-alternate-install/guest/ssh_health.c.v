// SPDX-License-Identifier: GPL-2.0-or-later
module main

import desktop.sessionipc
import encoding.base64
import os
import time

#include <grp.h>
#include <sys/mount.h>

fn C.mount(&char, &char, &char, usize, voidptr) int
fn C.setgroups(uint, &u32) int
fn C.pipe(&i32) int

const ssh_test_home = '/home/desktop-owner'
const ssh_test_runtime = '/run/slot-ssh'

fn ssh_fixture_key(key string) bool {
	if key.len != 68 { return false }
	wire := base64.decode(key)
	return wire.len == 51 && wire[..19].bytestr() == '\x00\x00\x00\x0bssh-ed25519\x00\x00\x00\x20'
		&& base64.encode(wire) == key
}

fn ssh_fixture_command(argv []string, input string) !string {
	mut child := os.new_process(argv[0])
	defer { child.close() }
	child.set_args(argv[1..])
	child.set_stdin_path(input)
	child.set_redirect_stdio_merged()
	child.run()
	output := child.stdout_slurp()
	child.wait()
	if child.code != 0 { return error('${argv[0]} ${argv[1]} failed (${child.code}): ${output}') }
	return output
}

fn prepare_ssh_fixture(serial int) !string {
	if !os.is_executable('/usr/sbin/sshd') || !os.is_executable('/usr/bin/vinix-session') {
		return error('the signed slot has no packaged OpenSSH or session helper')
	}
	mut client := [69]u8{}
	read_serial(serial, unsafe { &client[0] }, client.len)!
	public := unsafe { tos(&client[0], client.len - 1) }
	if client[68] != `\n` || !ssh_fixture_key(public) { return error('invalid trial client public key') }

	os.chmod('/', 0o755)!
	os.chmod('/etc/shadow', 0o600)!
	os.mkdir_all('/run')!
	if C.mount(c'tmpfs', c'/run', c'tmpfs', 0, unsafe { nil }) != 0 {
		return error('cannot create private temporary guest SSH state: ${os.last_error()}')
	}
	os.chmod('/run', 0o755)!
	os.mkdir(ssh_test_runtime, mode: 0o700)!
	password := ssh_test_runtime + '/password'
	os.write_file(password, 'disposable installed SSH health account\n')!
	os.chmod(password, 0o600)!
	ssh_fixture_command(['/usr/sbin/vinix-account', 'init'], '/dev/null')!
	ssh_fixture_command(['/usr/sbin/vinix-account', 'add', 'desktop-owner', 'Installed SSH fixture',
		'standard'], password)!
	os.rm(password)!
	if ssh_fixture_command(['/bin/busybox', 'id', '-u', 'desktop-owner'], '/dev/null')!.trim_space() != '1000' {
		return error('installed desktop account did not receive UID 1000')
	}
	directory := ssh_test_home + '/.ssh'
	os.mkdir(directory, mode: 0o700)!
	os.chown(directory, 1000, 1000)!
	authorized := directory + '/authorized_keys'
	os.write_file(authorized, 'ssh-ed25519 ${public}\n')!
	os.chmod(authorized, 0o600)!
	os.chown(authorized, 1000, 1000)!
	os.mkdir_all('/run/user')!
	os.mkdir(live_home, mode: 0o700)!
	os.chown(live_home, 1000, 1000)!
	ssh_fixture_command(['/bin/busybox', 'ip', 'link', 'set', 'lo', 'up'], '/dev/null')!
	key := ssh_test_runtime + '/host'
	ssh_fixture_command(['/usr/bin/ssh-keygen', '-q', '-N', '', '-t', 'ed25519', '-f', key],
		'/dev/null')!
	return key
}

fn serve_ssh_desktop(ready int) ! {
	if C.setgroups(0, unsafe { nil }) != 0 || C.setgid(1000) != 0 || C.setuid(1000) != 0 {
		return error('cannot enter the installed desktop account')
	}
	broker := sessionipc.session_start_broker(ssh_test_home) or { return error('cannot start the installed session broker') }
	defer { C.kill(broker, C.SIGTERM) }
	for _ in 0 .. 80 {
		if poll_desktop() {
			if C.write(ready, c'1', u32(1)) != 1 { return error('cannot confirm desktop polling') }
			for {
				time.sleep(200 * time.millisecond)
				if !poll_desktop() { return error('installed desktop poll failed') }
			}
		}
		time.sleep(50 * time.millisecond)
	}
	return error('installed broker did not answer the desktop poll')
}

fn serve_ssh_health(serial int, wait_for_frame bool) ! {
	key := prepare_ssh_fixture(serial)!
	args := ['-4', '-p', '22222', '-o', 'ListenAddress=0.0.0.0', '-o',
		'HostKeyAlgorithms=ssh-ed25519', '-o', 'PerSourcePenalties=no', '-h', key]
	settings := ssh_fixture_command(['/usr/sbin/sshd', '-T', '-C',
		'user=desktop-owner,host=localhost,addr=10.0.2.2', ...args], '/dev/null')!.split_into_lines()
	for expected in ['usepam yes', 'pamservicename vinix-sshd', 'passwordauthentication no',
		'permitrootlogin no', 'allowtcpforwarding no', 'allowstreamlocalforwarding no'] {
		if expected !in settings { return error('missing installed OpenSSH setting ${expected}') }
	}
	mut sshd := os.new_process('/usr/sbin/sshd')
	defer {
		if sshd.is_alive() { sshd.signal_term() }
		sshd.wait()
		sshd.close()
	}
	sshd.set_args(['-D', '-e', ...args])
	sshd.set_stdin_path('/dev/null')
	sshd.run()

	mut started := [2]i32{}
	if C.pipe(&started[0]) != 0 { return os.error_posix() }
	pid := C.fork()
	if pid < 0 {
		C.close(started[0])
		C.close(started[1])
		return os.error_posix()
	}
	if pid == 0 {
		C.close(started[0])
		serve_ssh_desktop(started[1]) or { report('VINIX SLOT FAIL ${err.msg()}') }
		C._exit(1)
	}
	C.close(started[1])
	defer {
		C.close(started[0])
		C.kill(pid, C.SIGKILL)
		mut status := 0
		C.waitpid(pid, &status, 0)
	}
	mut ready := u8(0)
	if C.read(started[0], &ready, u32(1)) != 1 || ready != `1` || !sshd.is_alive() {
		return error('installed SSH or the desktop worker exited before becoming ready')
	}
	public := os.read_file(key + '.pub')!.fields()
	if public.len < 2 || public[0] != 'ssh-ed25519' || !ssh_fixture_key(public[1]) {
		return error('invalid generated guest host key')
	}
	write_serial(serial, 'INSTALLED SSH READY ' + public[1])!
	mut control := [2]u8{}
	if wait_for_frame {
		read_serial(serial, unsafe { &control[0] }, control.len)!
		if control != [u8(`F`), `\n`]! { return error('invalid fixture first-frame request') }
		probe_first_frame()!
	}
	read_serial(serial, unsafe { &control[0] }, control.len)!
	if control != [u8(`P`), `\n`]! || C.kill(pid, C.SIGSTOP) != 0 {
		return error('cannot pause the trial desktop worker')
	}
	write_serial(serial, 'INSTALLED SSH POLLING PAUSED')!
	read_serial(serial, unsafe { &control[0] }, control.len)!
	if control != [u8(`Q`), `\n`]! { return error('invalid installed SSH shutdown request') }
}
