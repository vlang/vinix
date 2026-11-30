// SPDX-License-Identifier: GPL-2.0-or-later
module main

import accountcore
import authclient
import authproto
import os
import sessioncore
import sudocore
import time

#include <fcntl.h>
#include <pty.h>
#include <signal.h>
#include <sys/ioctl.h>
#include <termios.h>
#include <unistd.h>

fn C.raise(int) int
fn C.chdir(&char) int
fn C.openpty(&i32, &i32, voidptr, voidptr, voidptr) int
fn C.tcgetattr(int, &C.termios) int

struct C.termios {
	c_lflag u32
}

fn sudo_probe() int {
	match os.args[2] {
		'command' {
			println('uid=${os.getuid()} euid=${os.geteuid()} gid=${os.getgid()} cwd=${os.getwd()} home=${os.getenv('HOME')} path=${os.getenv('PATH')} sudo_user=${os.getenv('SUDO_USER')}')
			eprintln('sudo test stderr')
			println('argv=${os.args[3..].join('|')}')
			input := os.get_raw_line()
			println('stdin=${input.trim_right('\n')}')
			return 37
		}
		'signal' { C.raise(C.SIGTERM) }
		'no-terminal' {
			if C.setsid() < 0 { return 90 }
			argv := [c'/usr/bin/sudo', c'/sbin/init', c'sudo-probe', c'command', &char(unsafe { nil })]
			envp := [&char(unsafe { nil })]
			C.execve(argv[0], &argv[0], &envp[0])
		}
		else {}
	}
	return 90
}

fn sudo_wire_denial() int {
	command := sudocore.Command{ cwd: '/', argv: ['/sbin/init', 'sudo-probe', 'command'] }
	mut request := command.request(alex_password.bytes()) or { return 90 }
	defer { request.close() }
	fd := authclient.connect_root(authclient.default_socket) or { return 91 }
	defer { C.close(fd) }
	authproto.write_frame(fd, request) or { return 92 }
	mut reply := authproto.read_frame(fd) or { return 93 }
	defer { reply.close() }
	return if reply.code == authproto.status_denied { 0 } else { 94 }
}

fn sudo(args []string, input string, db accountcore.Database, user accountcore.User) Ran {
	return run(['/usr/bin/sudo', ...args], input, db, user)
}

fn terminal_output(fd int, marker string) !string {
	deadline := time.sys_mono_now() + 15_000_000_000
	mut buffer := [256]u8{}
	mut output := ''
	for time.sys_mono_now() < deadline {
		got := C.read(fd, &buffer[0], sizeof(buffer))
		if got < 0 && C.errno in [C.EAGAIN, C.EINTR] {
			C.usleep(20_000)
			continue
		}
		if got <= 0 { return error('terminal closed before ${marker}: ${output}') }
		output += buffer[..int(got)].bytestr()
		if output.contains(marker) { return output }
	}
	return error('terminal did not print ${marker}: ${output}')
}

fn terminal_sudo(db accountcore.Database, user accountcore.User, interrupt bool) ! {
	mut master := i32(-1)
	mut slave := i32(-1)
	if C.openpty(&master, &slave, unsafe { nil }, unsafe { nil }, unsafe { nil }) != 0 {
		return error('cannot open a test PTY')
	}
	defer {
		C.close(master)
		C.close(slave)
	}
	if C.fcntl(master, C.F_SETFL, C.O_NONBLOCK) != 0 {
		return error('cannot make the test PTY nonblocking')
	}
	pid := C.fork()
	if pid < 0 { return error('cannot fork the terminal client') }
	if pid == 0 {
		C.close(master)
		if C.setsid() < 0 { C._exit(91) }
		if C.ioctl(slave, u64(C.TIOCSCTTY), 0) != 0 { C._exit(92) }
		for fd in 0 .. 3 {
			if C.dup2(slave, fd) < 0 { C._exit(93) }
		}
		C.close(slave)
		sessioncore.become(db, user) or { C._exit(94) }
		argv := [c'/usr/bin/sudo', c'/sbin/init', c'sudo-probe', c'command', &char(unsafe { nil })]
		envp := [c'TERM=linux', &char(unsafe { nil })]
		C.execve(argv[0], &argv[0], &envp[0])
		C._exit(95)
	}
	mut reaped := false
	mut status := i32(0)
	defer {
		if !reaped {
			C.kill(pid, C.SIGKILL)
			C.waitpid(pid, &status, 0)
		}
	}
	terminal_output(master, '[sudo] password for alex: ') or {
		reaped = C.waitpid(pid, &status, C.WNOHANG) == pid
		return error('${err.msg()} (client status ${if reaped { status } else { -1 }})')
	}
	mut settings := C.termios{}
	if C.tcgetattr(slave, &settings) != 0 || settings.c_lflag & u32(C.ECHO) != 0 {
		return error('password prompt did not disable echo')
	}
	if interrupt {
		if C.kill(pid, C.SIGINT) != 0 { return error('cannot interrupt the prompt') }
	} else {
		secret := alex_password + '\n'
		if C.write(master, secret.str, uint(secret.len)) != secret.len {
			return error('cannot enter password')
		}
		output := terminal_output(master, 'uid=0')!
		if output.contains(alex_password) { return error('terminal echoed the password') }
		if C.write(master, c'terminal input\n', 15) != 15 {
			return error('cannot send command input')
		}
		terminal_output(master, 'stdin=terminal input')!
	}
	for _ in 0 .. 100 {
		if C.waitpid(pid, &status, C.WNOHANG) == pid {
			reaped = true
			break
		}
		C.usleep(50_000)
	}
	if !reaped || status != (if interrupt { 130 } else { 37 }) << 8 {
		return error('terminal client returned an unexpected status: ${status}')
	}
	if C.tcgetattr(slave, &settings) != 0 || settings.c_lflag & u32(C.ECHO) == 0 {
		return error('password prompt did not restore echo')
	}
}

fn scenario_sudo(mut t Test) {
	db := t.make_accounts()
	alex := must_user(db, 'alex')
	sam := must_user(db, 'sam')
	t.start_authd()
	command := ['/sbin/init', 'sudo-probe', 'command']
	denied := sudo(['-S', ...command], sam_password + '\n', db, sam)
	t.check(denied.status == 1 && denied.output.contains('not an administrator'), 'ordinary account used sudo: ${denied}')
	forged := run(['/sbin/init', 'sudo-wire-denial'], '', db, sam)
	t.check(forged.status == 0, "ordinary peer could submit another account's password directly: ${forged}")
	non_interactive := sudo(['-n', ...command], '', db, alex)
	t.check(non_interactive.status == 1 && non_interactive.output.contains('a password is required'), '-n accepted an administrator without a password: ${non_interactive}')
	no_tty := run(['/sbin/init', 'sudo-probe', 'no-terminal'], alex_password + '\n', db, alex)
	t.check(no_tty.status == 1 && no_tty.output.contains('terminal is required'), 'sudo accepted a pipe without -S: ${no_tty}')
	wrong := sudo(['-S', ...command], sam_password + '\n', db, alex)
	t.check(wrong.status == 1 && wrong.output.contains('authentication failed'), 'sudo accepted a wrong password: ${wrong}')
	if C.chdir(c'/tmp') == 0 {
		os.symlink('/sbin/init', '/tmp/sudo-test-command') or { t.check(false, 'cannot create test command') }
		large_argument := 'x'.repeat(4200)
		allowed := sudo(['-S', '-u', 'root', '--', './sudo-test-command', 'sudo-probe', 'command',
			'one; two', '', '--literal', large_argument, ''], alex_password + '\ncommand data\n', db, alex)
		t.check(allowed.status == 37 && allowed.output.contains('uid=0 euid=0 gid=0 cwd=/tmp home=/root path=/usr/sbin:/usr/bin:/sbin:/bin sudo_user=alex'), 'sudo failed to execute as root in the current directory: ${allowed.status} ${allowed.output.limit(300)}')
		t.check(allowed.output.contains('sudo test stderr') && allowed.output.contains('stdin=command data')
			&& allowed.output.contains('argv=one; two||--literal|${large_argument}|\n'), 'sudo did not preserve literal arguments and standard streams')
		missing := run(['/usr/bin/sudo', '-n', 'sudo-test-command'], '', none, none)
		t.check(missing.status == 127, 'sudo searched the working directory: ${missing}')
		os.chdir('/') or {}
	} else {
		t.check(false, 'cannot change directory for sudo test')
	}
	root := run(['/usr/bin/sudo', '-n', 'init', 'sudo-probe', 'signal'], '', none, none)
	t.check(root.status == 143, 'root could not use the fixed PATH without a password or signal status was lost: ${root}')
	terminal_sudo(db, alex, false) or { t.check(false, err.msg()) }
	terminal_sudo(db, alex, true) or { t.check(false, err.msg()) }
	for _ in 0 .. 5 { sudo(['-S', ...command], 'wrong password\n', db, alex) }
	throttled := sudo(['-S', ...command], alex_password + '\n', db, alex)
	t.check(throttled.status == 1 && throttled.output.contains('try again in'), 'sudo did not honor the shared throttle: ${throttled}')
	log := read_text('/var/log/vinix/auth.log')
	t.check(log.contains('uid=${alex.uid} sudo ./sudo-test-command: exit 37')
		&& log.contains('uid=${sam.uid} sudo /sbin/init: denied') && !log.contains(alex_password)
		&& !log.contains(sam_password) && !log.contains('one; two'), 'sudo audit leaked arguments or failed to record a decision')
}
