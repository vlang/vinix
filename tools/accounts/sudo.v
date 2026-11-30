// SPDX-License-Identifier: GPL-2.0-or-later
module main

import accountcore
import authclient
import authproto
import os
import sudocore

#include <errno.h>
#include <fcntl.h>
#include <signal.h>
#include <sys/socket.h>
#include <sys/time.h>
#include <termios.h>
#include <unistd.h>

$if linux {
	#include <sys/prctl.h>
	fn C.prctl(int, u64, u64, u64, u64) int
}

fn C.fcntl(int, int, ...int) int
fn C.isatty(int) int
fn C.tcgetattr(int, &C.termios) int
fn C.tcsetattr(int, int, &C.termios) int
fn C.tcgetpgrp(int) int
fn C.getpgrp() int
fn C.signal(int, voidptr) voidptr
fn C._exit(int)

struct C.termios {
mut:
	c_lflag u32
}

struct C.timeval {
	tv_sec  i64
	tv_usec i64
}

__global (
	prompt_fd    = int(-1)
	prompt_state C.termios
)

const usage = 'usage: sudo [-n | -S] [-u root] [--] command [argument ...]'
const prompt_signals = [C.SIGHUP, C.SIGINT, C.SIGQUIT, C.SIGTERM, C.SIGTSTP]

fn interrupted_prompt(signal int) {
	if prompt_fd >= 0 {
		C.tcsetattr(prompt_fd, C.TCSANOW, &prompt_state)
		C.write(prompt_fd, c'\n', 1)
	}
	C._exit(128 + signal)
}

fn read_password(user string, from_stdin bool) ![]u8 {
	fd := if from_stdin { 0 } else { C.open(c'/dev/tty', C.O_RDWR | C.O_NOCTTY | C.O_CLOEXEC) }
	if fd < 0 {
		return error('a terminal is required to read the password (use -S for standard input)')
	}
	defer { if !from_stdin { C.close(fd) } }
	if C.isatty(fd) != 1 {
		if from_stdin { return read_password_line(fd) }
		return error('cannot read the password from the terminal')
	}
	if C.tcgetpgrp(fd) != C.getpgrp() {
		return error('run sudo in the foreground to enter a password')
	}
	if C.tcgetattr(fd, &prompt_state) != 0 { return error('cannot read terminal settings') }
	mut previous := [5]voidptr{init: unsafe { nil }}
	for i, signal in prompt_signals {
		previous[i] = C.signal(signal, voidptr(interrupted_prompt))
	}
	prompt_fd = fd
	defer {
		C.tcsetattr(fd, C.TCSANOW, &prompt_state)
		prompt_fd = -1
		for i, signal in prompt_signals { C.signal(signal, previous[i]) }
	}
	mut quiet := prompt_state
	quiet.c_lflag &= ~u32(C.ECHO | C.ECHONL)
	if C.tcsetattr(fd, C.TCSAFLUSH, &quiet) != 0 { return error('cannot disable terminal echo') }
	prompt := '[sudo] password for ${user}: '
	output := if from_stdin { 2 } else { fd }
	C.write(output, prompt.str, uint(prompt.len))
	defer { C.write(output, c'\n', 1) }
	return read_password_line(fd)
}

fn read_password_line(fd int) ![]u8 {
	mut line := []u8{len: accountcore.max_password + 1}
	for i in 0 .. line.len {
		mut count := C.read(fd, unsafe { &line[i] }, 1)
		for count < 0 && C.errno == C.EINTR {
			count = C.read(fd, unsafe { &line[i] }, 1)
		}
		if count < 0 { break }
		if count == 0 || line[i] == `\n` {
			if i == 0 { break }
			line.trim(i)
			return line
		}
	}
	mut secret := authproto.Frame{ fields: [line] }
	secret.close()
	return error('missing, unreadable or too long password')
}

fn ensure_standard_streams() ! {
	for fd in 0 .. 3 {
		if C.fcntl(fd, C.F_GETFD) >= 0 { continue }
		mode := if fd == 0 { C.O_RDONLY } else { C.O_WRONLY }
		if C.errno != C.EBADF || C.open(c'/dev/null', mode) != fd {
			return error('cannot open standard streams')
		}
	}
}

fn transact(command sudocore.Command, password []u8) !authproto.Frame {
	mut request := command.request(password)!
	defer { request.close() }
	fd := authclient.connect_root(authclient.default_socket)!
	defer { C.close(fd) }
	authproto.write_frame(fd, request)!
	request.wipe()
	mut accepted := authproto.read_frame(fd)!
	if accepted.code != authproto.status_ok { return accepted }
	defer { accepted.close() }
	if accepted.fields.len != 0 { return error('invalid command acceptance') }
	// Authentication and descriptor transfer are bounded. The command's
	// duration is determined by the command itself.
	timeout := C.timeval{}
	if C.setsockopt(fd, C.SOL_SOCKET, C.SO_RCVTIMEO, &timeout, u32(sizeof(timeout))) != 0 {
		return error('cannot wait for command')
	}
	authproto.send_standard_streams(fd, [i32(0), 1, 2]!)!
	return authproto.read_frame(fd)
}

fn fail(message string, status int) {
	eprintln('sudo: ${message}')
	exit(status)
}

fn main() {
	mut non_interactive := false
	mut from_stdin := false
	mut index := 1
	for index < os.args.len && os.args[index].starts_with('-') {
		option := os.args[index]
		index++
		match option {
			'-h', '--help' {
				println(usage)
				return
			}
			'-n' { non_interactive = true }
			'-S' { from_stdin = true }
			'-u' {
				if index == os.args.len || os.args[index] != 'root' {
					fail('only -u root is supported', 2)
				}
				index++
			}
			'--' { break }
			else { fail(usage, 2) }
		}
	}
	if index == os.args.len || (non_interactive && from_stdin) { fail(usage, 2) }
	ensure_standard_streams() or { fail(err.msg(), 1) }
	unsafe { C.signal(C.SIGPIPE, C.SIG_IGN) }
	command := sudocore.Command{ argv: os.args[index..], cwd: os.getwd(), term: os.getenv('TERM') }
	mut reply := transact(command, []u8{}) or {
		fail(err.msg(), 1)
		return
	}
	defer { reply.close() }
	if reply.code == authproto.status_password_needed {
		if non_interactive { fail('a password is required', 1) }
		$if linux {
			if C.prctl(C.PR_SET_DUMPABLE, 0, 0, 0, 0) != 0 {
				fail('cannot protect password entry', 1)
			}
		}
		password := read_password(reply.text(0), from_stdin) or {
			fail(err.msg(), 1)
			return
		}
		reply.close()
		reply = transact(command, password) or {
			fail(err.msg(), 1)
			return
		}
	}
	match reply.code {
		authproto.status_ok {
			value := reply.text(0)
			status := value.int()
			if status < 0 || status > 255 || status.str() != value {
				fail('invalid command status', 1)
			}
			exit(status)
		}
		authproto.status_wait {
			fail('too many wrong passwords; try again in ${reply.text(0)} seconds', 1)
		}
		authproto.status_invalid { fail(reply.text(0), 2) }
		else { fail(reply.text(0), 1) }
	}
}
