// SPDX-License-Identifier: GPL-2.0-or-later
module activityhistory

#include <errno.h>
#include <fcntl.h>
#include <stdio.h>
#include <sys/file.h>
#include <sys/stat.h>
#include <unistd.h>

fn C.openat(int, &char, int, ...int) int
fn C.mkdirat(int, &char, u32) int
fn C.renameat(int, &char, int, &char) int
fn C.unlinkat(int, &char, int) int
fn C.fstat(int, &C.stat) int
fn C.fstatat(int, &char, &C.stat, int) int
fn C.flock(int, int) int
fn C.fsync(int) int

pub const directory_name = '.vinix-activity-history'
pub const file_name = 'samples.v1'
const temporary_name = 'samples.tmp'

pub enum OpenState {
	locked
	missing
	busy
	invalid
}

pub enum FileState {
	loaded
	missing
	invalid
}

pub struct Archive {
mut:
	directory int = -1
	lock      int = -1
pub mut:
	failed bool
}

pub fn (mut a Archive) close() {
	if a.lock >= 0 { C.close(a.lock) }
	if a.directory >= 0 { C.close(a.directory) }
	a.lock = -1
	a.directory = -1
}

pub fn open_home(home string) int {
	if home.len <= 1 || home[0] != `/` || home.index_u8(0) >= 0 { return -1 }
	return C.open(&char(home.str), C.O_RDONLY | C.O_DIRECTORY | C.O_CLOEXEC | C.O_NOFOLLOW, 0)
}

// -1 denotes absence. Only one-link, owner-only regular files are admitted.
fn open_file(directory int, name string, flags int, info &C.stat) int {
	fd := C.openat(directory, &char(name.str), flags | C.O_NOFOLLOW | C.O_CLOEXEC | C.O_NONBLOCK, 0o600)
	if fd < 0 { return if C.errno == C.ENOENT { -1 } else { -2 } }
	if C.fstat(fd, info) != 0 || info.st_uid != C.getuid() || info.st_nlink != 1
		|| u32(info.st_mode) & (u32(C.S_IFMT) | 0o7777) != u32(C.S_IFREG) | 0o600
		|| info.st_size < 0 || info.st_size > byte_limit {
		C.close(fd)
		return -2
	}
	return fd
}

fn open_directory(home int, create bool) int {
	if home < 0 || C.getuid() != C.geteuid() { return if create { -2 } else { -1 } }
	info := &C.stat{}
	defer { unsafe { free(info) } }
	if C.fstat(home, info) != 0 || info.st_uid != C.getuid() || u32(info.st_mode) & 0o022 != 0 {
		return if create { -2 } else { -1 }
	}
	if create && C.mkdirat(home, &char(directory_name.str), 0o700) != 0 && C.errno != C.EEXIST {
		return -2
	}
	directory := C.openat(home, &char(directory_name.str), C.O_RDONLY | C.O_DIRECTORY | C.O_CLOEXEC | C.O_NOFOLLOW, 0)
	if directory < 0 { return if C.errno == C.ENOENT { -1 } else { -2 } }
	if C.fstat(directory, info) != 0 || info.st_uid != C.getuid() || u32(info.st_mode) & 0o7777 != 0o700 {
		C.close(directory)
		return -2
	}
	return directory
}

pub fn (mut a Archive) acquire(home int, create bool) OpenState {
	if a.directory >= 0 { return .locked }
	a.directory = open_directory(home, create)
	if a.directory < 0 { return if a.directory == -2 || create { .invalid } else { .missing } }
	info := &C.stat{}
	defer { unsafe { free(info) } }
	if !create && C.fstatat(a.directory, &char(file_name.str), info, C.AT_SYMLINK_NOFOLLOW) != 0 {
		state := if C.errno == C.ENOENT { OpenState.missing } else { OpenState.invalid }
		a.close()
		return state
	}
	a.lock = open_file(a.directory, 'lock', C.O_RDWR | C.O_CREAT, info)
	if a.lock < 0 {
		a.close()
		return .invalid
	}
	if C.flock(a.lock, C.LOCK_EX | C.LOCK_NB) != 0 {
		state := if C.errno == C.EWOULDBLOCK || C.errno == C.EAGAIN {
			OpenState.busy
		} else {
			OpenState.invalid
		}
		a.close()
		return state
	}
	return .locked
}

pub fn (a &Archive) read() (Record, FileState) {
	info := &C.stat{}
	defer { unsafe { free(info) } }
	fd := open_file(a.directory, file_name, C.O_RDONLY, info)
	if fd < 0 { return Record{}, if fd == -1 { FileState.missing } else { FileState.invalid } }
	defer { C.close(fd) }
	if info.st_size < magic.len { return Record{}, .invalid }
	// Read through the admitted descriptor and probe for concurrent growth.
	mut data := []u8{len: int(info.st_size)}
	defer { unsafe { data.free() } }
	mut used := 0
	mut retries := 0
	for used < data.len {
		count := C.read(fd, unsafe { &data[used] }, u32(data.len - used))
		if count < 0 && C.errno == C.EINTR && retries < 8 {
			retries++
			continue
		}
		if count < 0 { return Record{}, .invalid }
		if count == 0 { break }
		used += int(count)
	}
	mut trailing := u8(0)
	if used != data.len || C.read(fd, unsafe { &trailing }, 1) != 0 { return Record{}, .invalid }
	record := decode(data) or { return Record{}, .invalid }
	return record, .loaded
}

fn owns_path(directory int, name string, original &C.stat) bool {
	current := &C.stat{}
	defer { unsafe { free(current) } }
	return C.fstatat(directory, &char(name.str), current, C.AT_SYMLINK_NOFOLLOW) == 0
		&& u32(current.st_mode) & u32(C.S_IFMT) == u32(C.S_IFREG)
		&& current.st_dev == original.st_dev && current.st_ino == original.st_ino
}

fn (a &Archive) owns_lock() bool {
	info := &C.stat{}
	defer { unsafe { free(info) } }
	return a.lock >= 0 && C.fstat(a.lock, info) == 0 && owns_path(a.directory, 'lock', info)
}

pub fn (a &Archive) remove_temporary() bool {
	info := &C.stat{}
	defer { unsafe { free(info) } }
	fd := open_file(a.directory, temporary_name, C.O_RDONLY, info)
	if fd < 0 { return fd == -1 }
	defer { C.close(fd) }
	return owns_path(a.directory, temporary_name, info)
		&& C.unlinkat(a.directory, &char(temporary_name.str), 0) == 0
}

fn sync(fd int) bool {
	for _ in 0 .. 4 {
		if C.fsync(fd) == 0 { return true }
		if C.errno != C.EINTR { return false }
	}
	return false
}

fn sync_parent(parent int, file int) bool {
	if sync(parent) { return true }
	return C.errno == C.EINVAL && sync(file)
}

fn write_all(fd int, data []u8) bool {
	mut done := 0
	mut retries := 0
	for done < data.len {
		wrote := C.write(fd, unsafe { &data[done] }, u32(data.len - done))
		if wrote < 0 && C.errno == C.EINTR && retries < 8 {
			retries++
			continue
		}
		if wrote <= 0 { return false }
		done += int(wrote)
	}
	return true
}

pub fn (mut a Archive) publish(data []u8, existing_only bool) bool {
	if !a.owns_lock() || !a.remove_temporary() {
		a.failed = true
		return false
	}
	expected := &C.stat{}
	defer { unsafe { free(expected) } }
	old := open_file(a.directory, file_name, C.O_RDONLY, expected)
	if old == -2 || (old < 0 && existing_only) {
		a.failed = true
		return false
	}
	defer { if old >= 0 { C.close(old) } }
	temporary := &char(temporary_name.str)
	fd := C.openat(a.directory, temporary, C.O_WRONLY | C.O_CREAT | C.O_EXCL | C.O_CLOEXEC | C.O_NOFOLLOW, 0o600)
	if fd < 0 {
		a.failed = true
		return false
	}
	info := &C.stat{}
	defer { unsafe { free(info) } }
	identified := C.fstat(fd, info) == 0
	mut published := false
	defer {
		if !published && identified && owns_path(a.directory, temporary_name, info) {
			C.unlinkat(a.directory, temporary, 0)
		}
		C.close(fd)
	}
	if !identified || !write_all(fd, data) || !sync(fd) || !owns_path(a.directory, temporary_name, info) {
		a.failed = true
		return false
	}
	current := &C.stat{}
	defer { unsafe { free(current) } }
	known := C.fstatat(a.directory, &char(file_name.str), current, C.AT_SYMLINK_NOFOLLOW) == 0
	if (old >= 0 && (!known || current.st_dev != expected.st_dev || current.st_ino != expected.st_ino))
		|| (old < 0 && (known || C.errno != C.ENOENT))
		|| !a.owns_lock()
		|| C.renameat(a.directory, temporary, a.directory, &char(file_name.str)) != 0 {
		a.failed = true
		return false
	}
	published = true
	a.failed = !sync_parent(a.directory, fd)
	return true
}

pub fn (mut a Archive) disable() bool {
	if !a.owns_lock() {
		a.failed = true
		return false
	}
	info := &C.stat{}
	defer { unsafe { free(info) } }
	fd := open_file(a.directory, file_name, C.O_RDONLY, info)
	if fd == -1 && a.remove_temporary() {
		a.failed = false
		return true
	}
	if fd < 0 || !a.remove_temporary() || !owns_path(a.directory, file_name, info)
		|| C.unlinkat(a.directory, &char(file_name.str), 0) != 0 {
		if fd >= 0 { C.close(fd) }
		a.failed = true
		return false
	}
	a.failed = !sync_parent(a.directory, fd)
	C.close(fd)
	return true
}
