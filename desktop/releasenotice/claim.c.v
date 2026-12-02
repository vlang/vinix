// SPDX-License-Identifier: GPL-2.0-or-later
module releasenotice

import desktop.diagnosticlog
import desktop.sessionruntime

#include <errno.h>
#include <fcntl.h>
#include <sys/file.h>
#include <sys/stat.h>
#include <unistd.h>

fn C.fstat(int, &C.stat) int
fn C.flock(int, int) int
fn C.ftruncate(int, u64) int
fn C.lseek(int, i64, int) i64

pub fn claim_current_boot() !bool {
	boot_id := diagnosticlog.current_boot_id()!
	defer { unsafe { boot_id.free() } }
	directory := sessionruntime.directory()
	defer { unsafe { directory.free() } }
	if !sessionruntime.private_directory(directory) {
		return error('release notice runtime directory is unavailable')
	}
	path := directory + '/release-notice'
	defer { unsafe { path.free() } }
	return claim(path, boot_id)
}

// claim returns true for the first publisher in this kernel boot. Keep
// the private inode across desktop reloads so all publishers lock it.
fn claim(path string, boot_id string) !bool {
	if !diagnosticlog.valid_boot_id(boot_id) {
		return error('invalid release notice boot identifier')
	}
	fd := C.open(path.str, C.O_RDWR | C.O_CREAT | C.O_NOFOLLOW | C.O_NONBLOCK | C.O_CLOEXEC, 0o600)
	if fd < 0 { return error('cannot open the release notice marker') }
	defer { C.close(fd) }
	mut info := C.stat{}
	if C.fstat(fd, unsafe { &info }) != 0 || info.st_uid != C.geteuid() || info.st_nlink != 1
		|| u32(info.st_mode) & (u32(C.S_IFMT) | 0o7777) != u32(C.S_IFREG) | 0o600 {
		return error('release notice marker has unsafe ownership or mode')
	}
	if C.flock(fd, C.LOCK_EX | C.LOCK_NB) != 0 {
		if C.errno in [C.EAGAIN, C.EWOULDBLOCK]! { return false }
		return error('cannot lock the release notice marker')
	}
	mut saved := [37]u8{}
	mut used := 0
	for used < saved.len {
		count := C.read(fd, unsafe { &saved[used] }, uint(saved.len - used))
		if count < 0 && C.errno == C.EINTR { continue }
		if count < 0 { return error('cannot read the release notice marker') }
		if count == 0 { break }
		used += int(count)
	}
	if used == boot_id.len && unsafe { tos(&saved[0], used) } == boot_id { return false }
	if C.ftruncate(fd, 0) != 0 || C.lseek(fd, 0, C.SEEK_SET) != 0 {
		return error('cannot write the release notice marker')
	}
	mut written := 0
	for written < boot_id.len {
		count := C.write(fd, unsafe { boot_id.str + written }, uint(boot_id.len - written))
		if count < 0 && C.errno == C.EINTR { continue }
		if count <= 0 { return error('cannot write the release notice marker') }
		written += int(count)
	}
	return true
}
