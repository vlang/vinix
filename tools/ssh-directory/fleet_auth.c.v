// SPDX-License-Identifier: GPL-2.0-or-later
module main

import accountcore
import os
import tools.fleet.fleetcore
import tools.sourcecommand

#include <signal.h>
#include <termios.h>
#include <unistd.h>

fn C.isatty(int) int
fn C.tcgetpgrp(int) int
fn C.getpgrp() int
fn C.tcgetattr(int, &C.termios) int
fn C.tcsetattr(int, int, &C.termios) int
fn C.signal(int, voidptr) voidptr
fn C._exit(int)

struct C.termios {
mut:
	c_lflag u32
}

const password_signals = [C.SIGHUP, C.SIGINT, C.SIGQUIT, C.SIGTERM, C.SIGTSTP]
const inventory_reply_limit = accountcore.max_ssh_reconciliation_batch * 2048 + 64

fn interrupted_password(signal int) {
	mut terminal := C.termios{}
	if C.tcgetattr(0, &terminal) == 0 {
		terminal.c_lflag |= u32(C.ECHO)
		C.tcsetattr(0, C.TCSAFLUSH, &terminal)
		C.write(2, c'\n', 1)
	}
	C._exit(128 + signal)
}

fn read_admin_password(host fleetcore.Host, mut buffer []u8) !int {
	if C.isatty(0) != 1 || C.isatty(2) != 1 || C.tcgetpgrp(0) != C.getpgrp() {
		return error('fleet review requires a foreground terminal for per-host administrator approval')
	}
	mut saved := C.termios{}
	if C.tcgetattr(0, &saved) != 0 || saved.c_lflag & u32(C.ECHO) == 0 {
		return error('cannot protect local password input on this terminal')
	}
	mut previous := [5]voidptr{init: unsafe { nil }}
	for index, signal in password_signals {
		previous[index] = C.signal(signal, voidptr(interrupted_password))
	}
	defer {
		C.tcsetattr(0, C.TCSAFLUSH, &saved)
		for index, signal in password_signals { C.signal(signal, previous[index]) }
		eprintln('')
	}
	mut quiet := saved
	quiet.c_lflag &= ~u32(C.ECHO)
	if C.tcsetattr(0, C.TCSAFLUSH, &quiet) != 0 { return error('cannot disable password echo') }
	eprint('${host.name} (${host.user}@${host.address}:${host.port}) Vinix administrator password: ')
	for index in 0 .. buffer.len {
		mut count := C.read(0, unsafe { &buffer[index] }, 1)
		for count < 0 && C.errno == C.EINTR {
			count = C.read(0, unsafe { &buffer[index] }, 1)
		}
		if count != 1 { break }
		if buffer[index] == `\n` {
			if index == 0 { break }
			return index + 1
		}
	}
	return error('administrator password is missing, unreadable or too long')
}

fn password_pipe(host fleetcore.Host) !os.Pipe {
	mut password := []u8{len: accountcore.max_password + 1}
	defer { accountcore.wipe(mut password) }
	length := read_admin_password(host, mut password)!
	mut pipe := os.pipe()!
	written := C.write(i32(pipe.write_fd), password.data, u32(length))
	if written != length {
		pipe.close()
		return error('cannot send administrator approval to SSH')
	}
	os.fd_close(pipe.write_fd)
	pipe.write_fd = -1
	return pipe
}

fn checked_inventory(text string, authority string) ![]accountcore.SshEnrollmentSnapshot {
	if text == '' { return []accountcore.SshEnrollmentSnapshot{} }
	snapshots := parse_snapshot_batch(text)!
	if snapshots.any(it.fingerprint != authority) {
		return error('SSH inventory contains an enrollment for a different authority')
	}
	return snapshots
}

fn captured_inventory(ssh string, pins string, host fleetcore.Host, authority string) ![]accountcore.SshEnrollmentSnapshot {
	mut pipe := password_pipe(host)!
	defer { pipe.close() }
	argv := fleetcore.ssh_arguments(ssh, pins, host, .pipe, ['/usr/bin/vinix-admin', 'users',
		'ssh-inventory', authority])
	result := sourcecommand.capture_input(argv, os.environ(), i32(pipe.read_fd), 120, inventory_reply_limit)!
	if result.status != 0 {
		return error('authenticated inventory failed (status ${result.status}); check SSH host trust and administrator access')
	}
	return checked_inventory(result.stdout, authority)
}
