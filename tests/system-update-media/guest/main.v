// SPDX-License-Identifier: GPL-2.0-or-later
module main

import os

#include <errno.h>
#include <fcntl.h>
#include <sys/reboot.h>
#include <sys/wait.h>
#include <unistd.h>

fn C.reboot(int) int
fn C.execv(&char, &&char) int
fn C.waitpid(int, &int, int) int
fn C.setgid(u32) int
fn C.setuid(u32) int

fn capture() ! {
	serial := $if arm64 {
		C.open(c'/dev/console', C.O_RDWR)
	} $else {
		C.open(c'/dev/com1', C.O_RDWR)
	}
	if serial < 0 { return error('cannot open the trial guest serial port') }
	defer { C.close(serial) }
	ready := 'TRIAL RECEIPT READY\n'
	if C.write(serial, ready.str, uint(ready.len)) != ready.len {
		return error('cannot announce the trial boot receipt')
	}
	mut nonce := [65]u8{}
	mut offset := 0
	for offset < nonce.len {
		count := C.read(serial, unsafe { &nonce[offset] }, u32(nonce.len - offset))
		if count < 0 && C.errno == C.EINTR { continue }
		if count <= 0 { return error('cannot read the trial boot challenge') }
		offset += int(count)
	}
	if nonce[64] != `\n` { return error('invalid trial boot challenge frame') }
	nonce[64] = 0
	path := c'/usr/bin/vinix-admin'
	pid := C.fork()
	if pid < 0 { return os.error_posix() }
	if pid == 0 {
		if C.dup2(serial, 1) < 0 || C.dup2(serial, 2) < 0 || C.setgid(1000) != 0 || C.setuid(1000) != 0 {
			C._exit(126)
		}
		mut argv := [path, c'updates', c'trial-receipt', unsafe { &char(&nonce[0]) }, &char(unsafe { nil })]!
		C.execv(path, unsafe { &argv[0] })
		C._exit(127)
	}
	mut status := 0
	if C.waitpid(pid, &status, 0) != pid || status != 0 {
		return error('guest vinix-admin trial-receipt failed')
	}
}

fn main() {
	capture() or { panic(err) }
	C.reboot(0x4321fedc)
}
