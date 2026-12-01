// SPDX-License-Identifier: GPL-2.0-or-later
module main

import desktop.diagnosticlog
import json2
import net
import os
import time

#include <fcntl.h>
#include <signal.h>
#include <unistd.h>
#include <sys/wait.h>

fn C.fork() int
fn C.setgid(u32) int
fn C.setuid(u32) int
fn C.waitpid(int, &i32, int) int
fn C.pause() int
fn C.dup2(int, int) int
fn C.kill(int, int) int

const admin = '/usr/bin/vinix-admin'
const system = '/usr/sbin/vinix-system'
const diagnostics = '/usr/bin/vinix-diagnostics'
const endpoint = '127.0.0.1:22244'

fn capture(argv []string) os.Result {
	mut command := os.new_process(argv[0])
	defer { command.close() }
	command.set_args(argv[1..])
	command.set_redirect_stdio_merged()
	command.set_stdin_path('/dev/null')
	command.run()
	output := command.stdout_slurp()
	command.wait()
	return os.Result{ exit_code: command.code, output: output }
}

fn checked(argv []string) !string {
	result := capture(argv)
	if result.exit_code != 0 { return error('${argv[0]} failed: ${result.output}') }
	return result.output
}

fn state(verb string, expected string) ! {
	result := checked([admin, 'services', 'ssh-${verb}'])!
	if !result.contains('Managed OpenSSH listener ${expected}') { return error(result) }
}

fn require_openssh() ! {
	mut client := net.dial_tcp(endpoint)!
	defer { client.close() or {} }
	client.set_read_timeout(2 * time.second)
	mut line := []u8{len: 80}
	count := client.read(mut line)!
	if !line[..count].bytestr().starts_with('SSH-2.0-OpenSSH_') {
		return error('listener did not speak OpenSSH')
	}
}

fn check_ordinary_denial() ! {
	child := C.fork()
	if child == 0 {
		if C.setgid(1000) != 0 || C.setuid(1000) != 0 { exit(2) }
		denied := capture([admin, 'services', 'ssh-stop'])
		direct := capture([system, 'ssh', 'stop'])
		log := capture([diagnostics, 'show', '--system'])
		exit(if denied.exit_code != 0 && denied.output.contains('not permitted')
			&& direct.exit_code != 0 && direct.output.contains('only root')
			&& log.exit_code != 0 && log.output.contains('require root') && !log.output.contains('sshd') {
			0
		} else {
			1
		})
	}
	mut status := i32(0)
	if child < 0 || C.waitpid(child, &status, 0) != child || status != 0 {
		return error('ordinary account reached the managed listener controls')
	}
}

fn events() ![]diagnosticlog.Event {
	text := checked([diagnostics, 'show', '--system'])!
	mut records := []diagnosticlog.Event{}
	for line in text.split_into_lines() {
		record := json2.decode[diagnosticlog.Event](line)!
		if record.kind in [.service_started, .service_start_failed, .service_exited, .service_stop_timeout] {
			if record.component != 'sshd' { return error('unexpected service component') }
			records << record
		}
	}
	return records
}

fn live_listener_pid(start_number int) !int {
	// The startup acknowledgement can arrive just before the journal write.
	for _ in 0 .. 30 {
		starts := events()!.filter(it.kind == .service_started)
		if starts.len == start_number && starts.last().pid > 1 {
			pid := starts.last().pid
			name := os.read_file('/proc/${pid}/comm') or { '' }
			if name.trim_space() in ['sshd', 'sshd.pam'] { return pid }
		}
		time.sleep(100 * time.millisecond)
	}
	return error('managed listener startup PID was not recorded')
}

fn wait_for_exit(pid int, signal int) ! {
	for _ in 0 .. 40 {
		for record in events()! {
			if record.kind == .service_exited && record.pid == pid {
				if record.value != signal { return error('wrong managed listener wait status') }
				return
			}
		}
		time.sleep(100 * time.millisecond)
	}
	return error('managed listener exit was not recorded')
}

fn check_lifecycle_records() ! {
	state('start', 'running')!
	abnormal := live_listener_pid(2)!
	if C.kill(abnormal, C.SIGKILL) != 0 { return error('could not stop disposable test listener') }
	wait_for_exit(abnormal, C.SIGKILL)!
	state('status', 'stopped')!

	state('start', 'running')!
	stalled := live_listener_pid(3)!
	if C.kill(stalled, C.SIGSTOP) != 0 { return error('could not pause disposable test listener') }
	state('stop', 'stopped')!
	wait_for_exit(stalled, C.SIGKILL)!
	log := events()!
	timeouts := log.filter(it.kind == .service_stop_timeout)
	if timeouts.len != 1 || timeouts[0].pid != stalled {
		return error('missing or duplicate stop timeout')
	}
	starts := log.filter(it.kind == .service_started)
	exits := log.filter(it.kind == .service_exited)
	failed := log.filter(it.kind == .service_start_failed)
	if starts.len != 3 || exits.len != 3 || failed.len != 2 || exits[0].pid != starts[0].pid
		|| failed.any(it.pid != 0 || it.value != 0) {
		return error('wrong managed listener lifecycle counts or identities')
	}
	exported := checked([diagnostics, 'export', '--system'])!
	if exported.contains('sshd') || exported.contains('time_unix') || exported.contains('pid')
		|| exported.contains('127.0.0.1') {
		return error('aggregate export exposed private listener details')
	}
	summary := json2.decode[diagnosticlog.Summary](exported)!
	if summary.version != 1 || summary.events.len != 4
		|| !summary.events.any(it.kind == .service_started && it.count == 3)
		|| !summary.events.any(it.kind == .service_exited && it.count == 3)
		|| !summary.events.any(it.kind == .service_start_failed && it.count == 2)
		|| !summary.events.any(it.kind == .service_stop_timeout && it.count == 1) {
		return error('aggregate export did not count the private lifecycle outcomes')
	}
}

fn exercise() ! {
	os.chmod('/root', 0o700)!
	checked(['/usr/sbin/vinix-account', 'init'])!
	checked(['/usr/sbin/vinix-account', 'add', 'ssh-viewer'])!
	checked(['/bin/busybox', 'ip', 'link', 'set', 'lo', 'up'])!
	mut authd := os.new_process('/usr/sbin/vinix-authd')
	authd.run()
	defer {
		authd.signal_term()
		authd.wait()
	}
	for _ in 0 .. 100 {
		if os.exists('/run/vinix/auth.sock') { break }
		time.sleep(30 * time.millisecond)
	}
	help := checked([admin, 'help', 'services'])!
	if !help.contains('services ssh-start') || !help.contains('services ssh-stop') {
		return error('missing help')
	}
	os.write_file('/etc/ssh/sshd_config', 'Port 22244\nListenAddress 127.0.0.1\nPerSourcePenalties no\n')!
	state('status', 'stopped')!
	if capture([admin, 'services', 'ssh-start']).exit_code == 0 {
		return error('startup accepted missing host keys')
	}
	checked(['/usr/bin/ssh-keygen', '-q', '-t', 'ed25519', '-N', '', '-f',
		'/etc/ssh/ssh_host_ed25519_key'])!
	os.write_file('/etc/ssh/sshd_config', 'Port 22243\nListenAddress 127.0.0.1\nPerSourcePenalties no\n')!
	mut occupied := net.listen_tcp(.ip, '127.0.0.1:22243', net.ListenOptions{})!
	blocked := capture([admin, 'services', 'ssh-start'])
	occupied.close()!
	if blocked.exit_code == 0 { return error('startup accepted an occupied listen port') }
	state('status', 'stopped')!
	os.write_file('/etc/ssh/sshd_config', 'Port 22244\nListenAddress 127.0.0.1\nPerSourcePenalties no\n')!
	state('start', 'running')!
	defer { capture([admin, 'services', 'ssh-stop']) }
	state('start', 'running')!
	state('status', 'running')!
	check_ordinary_denial()!
	require_openssh()!
	state('stop', 'stopped')!
	state('stop', 'stopped')!
	state('status', 'stopped')!
	if mut client := net.dial_tcp(endpoint) {
		client.close() or {}
		return error('listener port still accepts connections after stop')
	}
	check_lifecycle_records()!
	audit := os.read_file('/var/log/vinix/auth.log')!
	for action in ['start', 'status', 'stop'] {
		if !audit.contains('uid=0 run system-ssh-${action} as root: exit 0') {
			return error('missing audit outcome for ${action}')
		}
	}
}

fn main() {
	$if amd64 {
		fd := C.open(c'/dev/com1', C.O_WRONLY)
		if fd >= 0 {
			C.dup2(fd, 1)
			C.dup2(fd, 2)
			C.close(fd)
		}
	}
	println('HWTEST START managed-ssh')
	flush_stdout()
	exercise() or {
		println('HWTEST FAIL managed-ssh: ${err}')
		exit(1)
	}
	println('HWTEST PASS managed-ssh')
	flush_stdout()
	for { C.pause() }
}
