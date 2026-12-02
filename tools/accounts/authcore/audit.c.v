// SPDX-License-Identifier: GPL-2.0-or-later
module authcore

import os

#include <errno.h>
#include <fcntl.h>
#include <stdio.h>
#include <sys/file.h>
#include <sys/stat.h>
#include <unistd.h>

fn C.openat(int, &char, int, ...int) int
fn C.fstat(int, &C.stat) int
fn C.flock(int, int) int
fn C.pread(int, voidptr, uint, i64) int
fn C.ftruncate(int, u64) int
fn C.fsync(int) int
fn C.renameat(int, &char, int, &char) int
fn C.unlinkat(int, &char, int) int

const audit_limit = 256 * 1024
const audit_interrupted = ' [interrupted]\n'

struct AuditFile {
	fd   int = -1
	size i64
}

fn (file AuditFile) close() {
	if file.fd >= 0 {
		C.close(file.fd)
	}
}

fn open_audit_file(dir int, name string, flags int) !AuditFile {
	fd := C.openat(dir, &char(name.str), flags | C.O_NOFOLLOW | C.O_NONBLOCK | C.O_CLOEXEC,
		0o600)
	if fd < 0 {
		if flags & C.O_CREAT == 0 && C.errno == C.ENOENT {
			return AuditFile{}
		}
		return error('cannot open authentication log file')
	}
	mut info := C.stat{}
	if C.fstat(fd, unsafe { &info }) != 0 || info.st_uid != u32(os.geteuid()) || info.st_nlink != 1
		|| u32(info.st_mode) & (u32(C.S_IFMT) | 0o777) != u32(C.S_IFREG) | 0o600
		|| info.st_size < 0 {
		C.close(fd)
		return error('unsafe authentication log file')
	}
	return AuditFile{fd, info.st_size}
}

// A legacy deployment may have a larger, unbounded log. Keep the most recent
// complete lines that fit. The original stays in place until the slot is ready.
fn retain_legacy_audit(dir int, source AuditFile, previous string) ! {
	mut tail := []u8{len: audit_limit + 1}
	if C.pread(source.fd, tail.data, uint(tail.len), source.size - tail.len) != tail.len {
		return error('cannot read legacy authentication log')
	}
	mut first := 0
	for first < tail.len && tail[first] != `\n` {
		first++
	}
	mut end := tail.len
	for end > first + 1 && tail[end - 1] != `\n` {
		end--
	}
	temporary := previous + '.rotate'
	stale := open_audit_file(dir, temporary, C.O_RDONLY)!
	stale.close()
	if stale.fd >= 0 && C.unlinkat(dir, &char(temporary.str), 0) != 0 {
		return error('cannot remove interrupted authentication log rotation')
	}
	file := open_audit_file(dir, temporary, C.O_WRONLY | C.O_CREAT | C.O_EXCL)!
	defer {
		file.close()
		C.unlinkat(dir, &char(temporary.str), 0)
	}
	if end > first + 1 {
		count := end - first - 1
		if C.write(file.fd, unsafe { &tail[first + 1] }, uint(count)) != count {
			return error('cannot retain legacy authentication log')
		}
	}
	if C.fsync(file.fd) != 0 || C.renameat(dir, &char(temporary.str), dir, &char(previous.str)) != 0
		|| C.fsync(dir) != 0 {
		return error('cannot publish legacy authentication log')
	}
}

fn append_audit(path string, line string) ! {
	directory := os.dir(path)
	os.mkdir_all(directory, mode: 0o700)!
	dir := C.open(&char(directory.str), C.O_RDONLY | C.O_DIRECTORY | C.O_NOFOLLOW | C.O_CLOEXEC,
		0)
	if dir < 0 {
		return error('cannot open authentication log directory')
	}
	defer { C.close(dir) }
	mut info := C.stat{}
	if C.fstat(dir, unsafe { &info }) != 0 || info.st_uid != u32(os.geteuid())
		|| u32(info.st_mode) & 0o077 != 0 {
		return error('unsafe authentication log directory')
	}
	name := os.file_name(path)
	previous := name + '.1'
	// Lock the directory before creating either log slot. Concurrent first
	// opens must never race to create a separate lock file.
	for C.flock(dir, C.LOCK_EX) != 0 {
		if C.errno != C.EINTR {
			return error('cannot lock authentication log')
		}
	}
	flags := C.O_RDWR | C.O_CREAT | C.O_APPEND
	mut active := open_audit_file(dir, name, flags)!
	defer { active.close() }
	if active.size > audit_limit - line.len - audit_interrupted.len {
		older := open_audit_file(dir, previous, C.O_RDONLY)!
		older.close()
		if active.size > audit_limit {
			retain_legacy_audit(dir, active, previous)!
			if C.ftruncate(active.fd, 0) != 0 {
				return error('cannot reset the oversized authentication log')
			}
			active = AuditFile{ fd: active.fd }
		} else {
			if C.renameat(dir, &char(name.str), dir, &char(previous.str)) != 0 {
				return error('cannot rotate authentication log')
			}
			active.close()
			active = AuditFile{}
			active = open_audit_file(dir, name, flags | C.O_EXCL)!
		}
	}
	mut record := line
	if active.size > 0 {
		mut last := u8(0)
		if C.pread(active.fd, &last, 1, active.size - 1) != 1 {
			return error('cannot read authentication log boundary')
		}
		if last != `\n` {
			record = audit_interrupted + line
		}
	}
	if C.write(active.fd, record.str, uint(record.len)) != record.len {
		C.ftruncate(active.fd, u64(active.size))
		return error('cannot append authentication log record')
	}
}
