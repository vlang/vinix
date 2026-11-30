// SPDX-License-Identifier: GPL-2.0-or-later
module sudocore

import os

#include <errno.h>
#include <fcntl.h>
#include <poll.h>
#include <signal.h>
#include <sys/stat.h>
#include <sys/wait.h>
#include <unistd.h>

$if linux {
	#include <grp.h>
	#include <sys/syscall.h>
}

fn C.fork() int
fn C.fcntl(int, int, ...int) int
fn C.setsid() int
fn C.dup2(int, int) int
fn C.execve(&char, &&char, &&char) int
fn C._exit(int)
fn C.chdir(&char) int
fn C.umask(u32) u32
fn C.signal(int, voidptr) voidptr
fn C.kill(int, int) int
fn C.poll(&C.pollfd, u64, int) int
fn C.waitpid(int, &i32, int) int

$if linux {
	fn C.syscall(i64, ...) i64
	fn C.setgroups(uint, &u32) int
	fn C.setresgid(u32, u32, u32) int
	fn C.setresuid(u32, u32, u32) int
}

struct C.pollfd {
mut:
	fd      int
	events  i16
	revents i16
}

const search_path = ['/usr/sbin', '/usr/bin', '/sbin', '/bin']

fn c_strings(values []string) []&char {
	mut pointers := []&char{cap: values.len + 1}
	for value in values {
		pointers << &char(value.str)
	}
	pointers << &char(unsafe { nil })
	return pointers
}

fn start(command Command, streams [3]i32, uid u32, gid u32, user string) int {
	name := command.argv[0]
	mut candidates := [name]
	if !name.contains('/') {
		candidates = search_path.map(it + '/' + name)
	}
	argv := c_strings(command.argv)
	mut environment := ['PATH=' + search_path.join(':'), 'HOME=/root', 'USER=root', 'LOGNAME=root',
		'SHELL=/bin/sh', 'LANG=C', 'SUDO_USER=${user}', 'SUDO_UID=${uid}', 'SUDO_GID=${gid}']
	if command.term != '' {
		environment << 'TERM=' + command.term
	}
	envp := c_strings(environment)
	pid := C.fork()
	if pid != 0 {
		return pid
	}
	if !prepare_child(streams) {
		eprintln('sudo: cannot prepare command process')
		C._exit(126)
	}
	if C.chdir(&char(command.cwd.str)) != 0 {
		eprintln('sudo: cannot enter ${command.cwd}')
		C._exit(126)
	}
	C.umask(0o022)
	mut failure := C.ENOENT
	for candidate in candidates {
		C.execve(&char(candidate.str), &argv[0], &envp[0])
		match C.errno {
			C.ENOENT, C.ENOTDIR {}
			C.EACCES { failure = C.EACCES }
			else {
				failure = C.errno
				break
			}
		}
	}
	eprintln('sudo: ${name}: ${os.get_error_msg(failure)}')
	C._exit(if failure == C.ENOENT { 127 } else { 126 })
	return -1
}

fn prepare_child(streams [3]i32) bool {
	mut sources := streams.clone()
	// The service may have started with closed standard streams. Move any
	// received descriptors in that range before overwriting their slots.
	for index, fd in sources {
		if fd < 3 {
			replacement := C.fcntl(fd, C.F_DUPFD_CLOEXEC, 3)
			if replacement < 0 { return false }
			sources[index] = replacement
		}
	}
	for target, fd in sources {
		if C.dup2(fd, target) < 0 { return false }
	}
	$if linux {
		if C.syscall(C.SYS_close_range, u32(3), ~u32(0), u32(0)) != 0 { return false }
		if C.setgroups(0, unsafe { nil }) != 0 || C.setresgid(0, 0, 0) != 0
			|| C.setresuid(0, 0, 0) != 0 {
			return false
		}
	} $else {
		return false
	}
	unsafe { C.signal(C.SIGPIPE, C.SIG_DFL) }
	return C.setsid() >= 0
}

// Takes ownership of streams. The command runs for as long as the connection
// stays open. A caller that disappears cannot leave its foreground job behind.
pub fn execute(connection int, command Command, streams [3]i32, uid u32, gid u32, user string) !int {
	pid := start(command, streams, uid, gid, user)
	for fd in streams { C.close(fd) }
	if pid < 0 { return error('cannot start command') }
	mut status := i32(0)
	for {
		waited := C.waitpid(pid, &status, C.WNOHANG)
		if waited == pid { break }
		if waited < 0 && C.errno != C.EINTR { return error('cannot wait for command') }
		mut client := C.pollfd{ fd: connection, events: i16(C.POLLIN) }
		ready := C.poll(&client, 1, 100)
		if ready > 0 || (ready < 0 && C.errno != C.EINTR) {
			// The wire protocol has no more client messages. Cancel on hangup
			// or extra data, including when the child is still entering setsid.
			C.kill(-pid, C.SIGKILL)
			C.kill(pid, C.SIGKILL)
			for {
				if C.waitpid(pid, &status, 0) >= 0 || C.errno != C.EINTR { break }
			}
			return error('command canceled after client disconnect')
		}
	}
	return if status & 0x7f == 0 { (status >> 8) & 0xff } else { 128 + (status & 0x7f) }
}
