// SPDX-License-Identifier: GPL-2.0-or-later
module main

import desktop.diagnosticlog
import desktop.sessionipc
import os
import time

#include <fcntl.h>
#include <grp.h>
#include <sys/wait.h>
#include <unistd.h>

fn C.dup2(int, int) int
fn C.setgroups(uint, &u32) int
fn C.setgid(u32) int
fn C.setuid(u32) int
fn C._exit(int)

const owner = 'desktop-owner'
const reader = 'desktop-reader'
const home = '/home/' + owner
const fixture = '/root/ssh-health-fixture'

fn report(line string) {
	println(line)
	flush_stdout()
}

fn new_command(argv []string, input string) &os.Process {
	mut child := os.new_process(argv[0])
	child.set_args(argv[1..])
	child.set_stdin_path(input)
	return child
}

fn checked(argv []string, input string) !string {
	mut child := new_command(argv, input)
	defer { child.close() }
	child.set_redirect_stdio_merged()
	child.run()
	output := child.stdout_slurp()
	child.wait()
	if child.code != 0 { return error('${argv[0]} ${argv[1]} failed (${child.code}): ${output}') }
	return output
}

fn await_path(path string, seconds int) ! {
	deadline := time.sys_mono_now() + seconds * time.second
	for time.sys_mono_now() < deadline {
		if os.exists(path) { return }
		time.sleep(30 * time.millisecond)
	}
	return error('timed out waiting for ${path}')
}

fn account(name string) !u32 {
	checked(['/usr/sbin/vinix-account', 'add', name, 'SSH health fixture', 'standard'],
		fixture + '/password')!
	uid := checked(['/bin/busybox', 'id', '-u', name], '/dev/null')!.trim_space().u32()
	if uid < 1000 { return error('expected an ordinary account for ${name}') }
	directory := '/home/${name}/.ssh'
	os.mkdir(directory, mode: 0o700)!
	os.chown(directory, int(uid), int(uid))!
	key := directory + '/authorized_keys'
	os.cp(fixture + '/client.pub', key)!
	os.chmod(key, 0o600)!
	os.chown(key, int(uid), int(uid))!
	runtime := '/run/user/${uid}'
	os.mkdir(runtime, mode: 0o700)!
	os.chown(runtime, int(uid), int(uid))!
	return uid
}

fn poll_until(marker string) ! {
	deadline := time.sys_mono_now() + 70 * time.second
	for !os.exists(marker) && time.sys_mono_now() < deadline {
		reply := sessionipc.session_call('take', [])!
		if reply != 'empty' { return error('unexpected private poll response') }
		unsafe { reply.free() }
		time.sleep(100 * time.millisecond)
	}
	if !os.exists(marker) { return error('timed out polling for ${marker}') }
}

fn desktop(uid u32) ! {
	if C.setgroups(0, unsafe { nil }) != 0 || C.setgid(uid) != 0 || C.setuid(uid) != 0 {
		return error('cannot enter the desktop account')
	}
	await_path(home + '/start', 90)!
	path := sessionipc.session_runtime_directory()
	if os.exists(path) { return error('health lookup created a runtime directory') }
	broker := sessionipc.session_start_broker(home) or { return error('cannot launch the session broker') }
	defer { sessionipc.session_close_control() }
	await_path(path + '/broker', 5)!
	report('SSH HEALTH BROKER READY')
	await_path(home + '/poll', 20)!
	report('SSH HEALTH POLLING')
	poll_until(home + '/pause')!
	report('SSH HEALTH PAUSED')
	await_path(home + '/resume', 20)!
	report('SSH HEALTH RESUMED')
	poll_until(home + '/shutdown')!
	if !sessionipc.session_call_ok('shutdown', []) { return error('cannot shut down the broker') }
	mut status := 0
	if C.waitpid(broker, &status, 0) != broker || status != 0 {
		return error('session broker did not exit cleanly')
	}
	report('SSH HEALTH BROKER STOPPED')
}

fn qualify() ! {
	os.chmod('/', 0o755)!
	os.chmod('/root', 0o700)!
	os.chmod('/etc/shadow', 0o600)!
	os.mkdir_all('/run/user')!
	checked(['/usr/sbin/vinix-account', 'init'], '/dev/null')!
	owner_uid := account(owner)!
	reader_uid := account(reader)!
	if owner_uid == reader_uid { return error('SSH fixture accounts share a UID') }
	os.rm(fixture + '/password')!
	checked(['/bin/busybox', 'ip', 'link', 'set', 'lo', 'up'], '/dev/null')!
	key := '/etc/ssh/ssh_host_health_key'
	os.chmod(key, 0o600)!
	options := ['-4', '-p', '22222', '-o', 'ListenAddress=0.0.0.0', '-o',
		'HostKeyAlgorithms=ssh-ed25519', '-o', 'PerSourcePenalties=no', '-h', key]
	config := checked(['/usr/sbin/sshd', '-T', '-C', 'user=${owner},host=localhost,addr=10.0.2.2',
		...options], '/dev/null')!.split_into_lines()
	for expected in ['usepam yes', 'pamservicename vinix-sshd', 'passwordauthentication no',
		'permitrootlogin no', 'allowtcpforwarding no', 'allowstreamlocalforwarding no'] {
		if expected !in config { return error('missing OpenSSH fixture setting ${expected}') }
	}
	mut sshd := new_command(['/usr/sbin/sshd', '-D', '-e', ...options], '/dev/null')
	sshd.run()
	defer {
		if sshd.is_alive() { sshd.signal_term() }
		sshd.wait()
		sshd.close()
	}
	boot_id := diagnosticlog.current_boot_id()!
	pid := C.fork()
	if pid < 0 { return os.error_posix() }
	if pid == 0 {
		desktop(owner_uid) or {
			report('SSH HEALTH WORKER FAIL ${err}')
			C._exit(1)
		}
		C._exit(0)
	}
	report('SSH HEALTH BOOT ${boot_id} ${owner_uid} ${reader_uid}')
	mut status := 0
	if C.waitpid(pid, &status, 0) != pid || status != 0 {
		return error('desktop worker failed')
	}
	await_path(home + '/finish', 20)!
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
	report('HWTEST START installed-health-ssh-guest')
	qualify() or {
		report('HWTEST FAIL installed-health-ssh-guest ${err}')
		return
	}
	report('HWTEST PASS installed-health-ssh-guest')
	for { time.sleep(time.second) }
}
