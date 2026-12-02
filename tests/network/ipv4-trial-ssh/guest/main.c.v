// SPDX-License-Identifier: GPL-2.0-or-later
module main

import os
import time

#include <fcntl.h>
#include <unistd.h>

fn C.dup2(int, int) int

const user = 'trial-admin'
const home = '/home/' + user
const account = '/usr/sbin/vinix-account'
const password_path = '/root/fixture-password'
const journal = '/var/log/vinix-diagnostics/events.jsonl'

fn checked(argv []string, input string) !string {
	mut cmd := os.new_process(argv[0])
	defer { cmd.close() }
	cmd.set_args(argv[1..])
	cmd.set_stdin_path(input)
	cmd.set_redirect_stdio_merged()
	cmd.run()
	output := cmd.stdout_slurp()
	cmd.wait()
	if cmd.code != 0 { return error('${argv[0]} failed: ${output}') }
	return output
}

fn start(argv []string) &os.Process {
	mut cmd := os.new_process(argv[0])
	cmd.set_args(argv[1..])
	cmd.set_stdin_path('/dev/null')
	cmd.run()
	return cmd
}

fn stop(mut cmd os.Process) {
	if cmd.is_alive() { cmd.signal_term() }
	cmd.wait()
	cmd.close()
}

fn marker(text string) {
	println(text)
	flush_stdout()
}

fn wait_path(path string, mut child os.Process, seconds int) ! {
	deadline := time.sys_mono_now() + seconds * time.second
	for time.sys_mono_now() < deadline && child.is_alive() {
		if os.exists(path) { return }
		time.sleep(100 * time.millisecond)
	}
	return error('daemon exited or timed out waiting for ${path}')
}

fn configure_account() !int {
	checked([account, 'init'], '/dev/null')!
	checked([account, 'add', user, 'IPv4 trial SSH fixture', 'admin'], password_path)!
	os.rm(password_path)!
	uid := checked(['/bin/busybox', 'id', '-u', user], '/dev/null')!.trim_space().int()
	if uid < 1000 { return error('unexpected SSH fixture account UID') }
	os.mkdir(home + '/.ssh', mode: 0o700)!
	os.chown(home + '/.ssh', uid, uid)!
	keys := home + '/.ssh/authorized_keys'
	os.cp('/root/fixture-client.pub', keys)!
	os.chmod(keys, 0o600)!
	os.chown(keys, uid, uid)!
	return uid
}

fn watch_trials(uid int, mut sshd os.Process) ! {
	mut phase := 0
	deadline := time.sys_mono_now() + 100 * time.second
	for time.sys_mono_now() < deadline && sshd.is_alive() {
		text := os.read_file(journal) or { '' }
		statuses := text.split_into_lines().filter(it.contains('"kind":"service_exited","component":"ipv4-trial"'))
		if phase == 0 && statuses.len == 1 && statuses[0].contains('"value":0') {
			phase = 1
			marker('IPV4 SSH CONFIRMED')
		}
		if phase == 1 && statuses.len == 2 && statuses[1].contains('"value":256') {
			phase = 2
			marker('IPV4 SSH RESTORED')
		}
		if phase == 2 && os.is_file(home + '/finish') {
			if text.count('"kind":"ipv4_trial_confirmed","component":"ipv4-trial","pid":0,"value":0') != 1
				|| text.count('"kind":"ipv4_trial_expired","component":"ipv4-trial","pid":0,"value":0') != 1 {
				return error('missing fixed journal records for confirmation and expiry')
			}
			log := os.read_file('/var/log/vinix/auth.log')!
			if log.count('uid=${uid} run network-ipv4-profile-trial as ${user}: exit 0') != 2
				|| log.count('uid=${uid} run network-ipv4-profile-confirm as ${user}: exit 0') != 1
				|| log.count('uid=${uid} run network-ipv4-profile-trial-status-json as ${user}: exit 0') != 2 {
				return error('incorrect audited trial, status or confirmation outcomes')
			}
			marker('IPV4 SSH AUDITED uid=${uid} trials=2 status=2 confirmed=1 restored=1')
			marker('IPV4 SSH OUTCOMES confirmed=1 expired=1')
			return
		}
		time.sleep(100 * time.millisecond)
	}
	return error('expected trial outcomes or SSH finish marker were missing')
}

fn qualify() ! {
	for path in ['/root', '/var/log/vinix'] { os.chmod(path, 0o700)! }
	os.chmod('/etc/shadow', 0o600)!
	uid := configure_account()!
	mut authd := start(['/usr/sbin/vinix-authd'])
	defer { stop(mut authd) }
	wait_path('/run/vinix/auth.sock', mut authd, 5)!
	mut sshd := start(['/usr/sbin/sshd', '-D', '-e', '-4', '-p', '22222', '-h', '/etc/ssh/fixture-host'])
	defer { stop(mut sshd) }
	marker('IPV4 SSH READY')
	watch_trials(uid, mut sshd)!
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
	qualify() or {
		marker('IPV4 SSH FAIL: ${err.msg()}')
		for { time.sleep(time.second) }
	}
	marker('IPV4 SSH PASS')
	for { time.sleep(time.second) }
}
