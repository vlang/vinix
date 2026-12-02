// SPDX-License-Identifier: GPL-2.0-or-later
module main

import os
import time

#include <errno.h>
#include <fcntl.h>
#include <grp.h>
#include <sys/mount.h>
#include <sys/stat.h>
#include <sys/wait.h>
#include <unistd.h>

fn C.mount(&char, &char, &char, usize, voidptr) int
fn C.umount(&char) int
fn C.lseek(int, i64, int) i64
fn C.fork() int
fn C.waitpid(int, &int, int) int
fn C.setgroups(usize, voidptr) int
fn C.setgid(u32) int
fn C.setuid(u32) int
fn C._exit(int)

const path = '/mnt/share-proof.txt'
const original_text = 'vinix managed share original\n'
const updated_text = 'vinix managed share updated\n'
const mount_options = 'trans=virtio,version=9p2000.L,cache=none,msize=65536'

fn fail(operation string) IError {
	return error('${operation}: errno=${C.errno}')
}

fn serial() ! {
	fd := C.open(c'/dev/com1', C.O_WRONLY)
	if fd < 0 { return fail('open serial console') }
	if C.dup2(fd, 1) != 1 || C.dup2(fd, 2) != 2 { return fail('redirect serial console') }
	if fd > 2 { C.close(fd) }
}

fn read_proof(fd int) !string {
	if C.lseek(fd, 0, C.SEEK_SET) != 0 { return fail('rewind share proof') }
	mut buffer := [64]u8{}
	mut used := 0
	for used < buffer.len {
		count := unsafe { C.read(fd, &buffer[used], usize(buffer.len - used)) }
		if count < 0 && C.errno == C.EINTR { continue }
		if count < 0 { return fail('read share proof') }
		if count == 0 { return buffer[..used].bytestr() }
		used += int(count)
	}
	return error('share proof exceeds the fixture size')
}

fn require_read_only(fd int, operation string) ! {
	if fd >= 0 {
		C.close(fd)
		return error('${operation} succeeded on the read-only export')
	}
	if C.errno != C.EROFS { return fail('${operation} did not return EROFS') }
}

fn developer() ! {
	if unsafe { C.setgroups(0, nil) } != 0 || C.setgid(1000) != 0 || C.setuid(1000) != 0
		|| os.getuid() != 1000 || os.geteuid() != 1000 || os.getgid() != 1000 || os.getegid() != 1000 {
		return fail('switch to UID and GID 1000')
	}
	fd := C.open(path.str, C.O_RDONLY)
	if fd < 0 { return fail('open original share proof') }
	defer { C.close(fd) }
	if os.stat(path)!.mode & 0o777 != 0o666 || read_proof(fd)! != original_text {
		return error('wrong file modes or contents for the exported proof')
	}
	require_read_only(C.open(path.str, C.O_WRONLY | C.O_TRUNC), 'truncate')!
	require_read_only(C.open(c'/mnt/guest-write.txt', C.O_WRONLY | C.O_CREAT | C.O_EXCL,
		int(0o644)), 'create')!
	println('VINIX MANAGED SHARE READY uid=1000 gid=1000 truncate=EROFS create=EROFS')
	deadline := time.sys_mono_now() + u64(30 * time.second)
	for time.sys_mono_now() < deadline {
		if read_proof(fd)! == updated_text {
			println('VINIX MANAGED SHARE READBACK retained-fd')
			return
		}
		time.sleep(100 * time.millisecond)
	}
	return error('host update did not reach the retained descriptor')
}

fn qualify() ! {
	$if amd64 {
		serial()!
	}
	if os.uname().sysname != 'Vinix' { return error('qualification requires a Vinix guest') }
	os.mkdir_all('/mnt')!
	// Request a writable guest attachment so the two EROFS replies exercise
	// the export itself. The fixture's host directory and file allow writes.
	if unsafe { C.mount(c'vinix-share', c'/mnt', c'9p', 0, mount_options.str) } != 0 {
		return fail('mount the managed virtio 9p share')
	}
	child := C.fork()
	if child < 0 { return fail('fork the ordinary guest account') }
	if child == 0 {
		developer() or {
			eprintln('VINIX MANAGED SHARE FAIL ${err.msg()}')
			C._exit(1)
		}
		C._exit(0)
	}
	mut status := 0
	for C.waitpid(child, unsafe { &status }, 0) != child {
		if C.errno != C.EINTR { return fail('wait for the ordinary guest account') }
	}
	if status != 0 { return error('ordinary account checks failed') }
	if C.umount(c'/mnt') != 0 { return fail('unmount the managed share') }
	println('VINIX MANAGED SHARE PASS')
}

fn main() {
	qualify() or { eprintln('VINIX MANAGED SHARE FAIL ${err.msg()}') }
	for { time.sleep(time.second) }
}
