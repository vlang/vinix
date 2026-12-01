// SPDX-License-Identifier: GPL-2.0-or-later
module main

import net
import os
import time

#include <fcntl.h>
#include <unistd.h>
#include <sys/wait.h>

fn C.fork() int
fn C.setgid(u32) int
fn C.setuid(u32) int
fn C.waitpid(int, &i32, int) int
fn C.pause() int
fn C.dup2(int, int) int

const admin = '/usr/bin/vinix-admin'
const system = '/usr/sbin/vinix-system'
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
		exit(if denied.exit_code != 0 && denied.output.contains('not permitted')
			&& direct.exit_code != 0 && direct.output.contains('only root') {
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
