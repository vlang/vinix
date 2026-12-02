// SPDX-License-Identifier: GPL-2.0-or-later
module main

import os

#include <sys/reboot.h>
#include <sys/wait.h>
#include <errno.h>
#include <unistd.h>
#include <fcntl.h>

fn C.reboot(int) int
fn C.sync()
fn C.execv(&char, &&char) int
fn C.waitpid(int, &int, int) int
fn C.setgid(u32) int
fn C.setuid(u32) int

fn report(message string) {
	serial := C.open(c'/dev/com1', C.O_WRONLY)
	if serial < 0 { println(message); return }
	line := message + '\n'
	C.write(serial, line.str, uint(line.len))
	C.close(serial)
}

fn verify() ! {
	release := os.read_file('/etc/vinix-release')!.trim_space()
	mut root := ''
	for line in os.read_file('/proc/mounts')!.split_into_lines() {
		fields := line.fields()
		if fields.len >= 3 && fields[1] == '/' { root = fields[2] }
	}
	if root == 'tmpfs' {
		report('VINIX SLOT LIVE ${release}')
		return
	}
	if root != 'ext2' || os.read_file('/.vinix-image-id')!.trim_space() == '' {
		return error('expected a prepared installed ext2 root')
	}
	admin := os.is_file('/usr/bin/vinix-admin')
	slot := os.read_file('/proc/vinix_installed_slot') or { '' }
	if admin && slot == '' {
		if !os.is_file('/.vinix-source-image-id') {
			return error('installer did not retain the signed source marker')
		}
		mut receipt := os.new_process('/usr/bin/vinix-admin')
		defer { receipt.close() }
		receipt.set_args(['updates', 'installed-receipt', '1'.repeat(64)])
		receipt.set_redirect_stdio()
		receipt.wait()
		if receipt.code != 1 || receipt.stdout_slurp() != ''
			|| !receipt.stderr_slurp().contains('after a disk-only boot') {
			return error('installation boot produced an installed-slot receipt')
		}
		report('INSTALLED RECEIPT REFUSED DURING INSTALLATION')
	}
	path := '/root/persistent-slot-marker'
	marker := 'private data for ${release}\n'
	if os.exists(path) {
		if os.read_file(path)! != marker { return error('wrong persistent marker') }
		report('VINIX SLOT EXISTING ${release}')
	} else {
		os.write_file(path, marker)!
		C.sync()
		report('VINIX SLOT CREATED ${release}')
	}
	if admin && slot != '' {
		capture_receipt()!
	}
}

fn capture_receipt() ! {
	serial := C.open(c'/dev/com1', C.O_RDWR)
	if serial < 0 { return error('cannot open receipt serial port') }
	defer { C.close(serial) }
	ready := 'INSTALLED RECEIPT READY\n'
	if C.write(serial, ready.str, uint(ready.len)) != ready.len { return error('cannot announce receipt') }
	mut nonce := [65]u8{}
	mut offset := 0
	for offset < nonce.len {
		count := C.read(serial, unsafe { &nonce[offset] }, u32(nonce.len - offset))
		if count < 0 && C.errno == C.EINTR { continue }
		if count <= 0 { return error('cannot read installed boot challenge') }
		offset += int(count)
	}
	if nonce[64] != `\n` { return error('invalid installed boot challenge frame') }
	nonce[64] = 0
	path := c'/usr/bin/vinix-admin'
	pid := C.fork()
	if pid < 0 { return os.error_posix() }
	if pid == 0 {
		if C.dup2(serial, 1) < 0 || C.dup2(serial, 2) < 0 || C.setgid(1000) != 0 || C.setuid(1000) != 0 {
			C._exit(126)
		}
		mut args := [path, c'updates', c'installed-receipt', unsafe { &char(&nonce[0]) }, &char(unsafe { nil })]!
		C.execv(path, unsafe { &args[0] })
		C._exit(127)
	}
	mut status := 0
	if C.waitpid(pid, &status, 0) != pid || status != 0 { return error('guest installed-receipt failed') }
}

fn main() {
	verify() or { report('VINIX SLOT FAIL ${err}') }
	C.sync()
	C.reboot(0x4321fedc)
}
