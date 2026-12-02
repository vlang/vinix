// SPDX-License-Identifier: GPL-2.0-or-later
module ovmfboot

import crypto.rand
import os

#include <errno.h>
#include <fcntl.h>
#include <sys/stat.h>
#include <unistd.h>

fn C.open(&char, int, ...int) int
fn C.openat(int, &char, int, ...int) int
fn C.fstat(int, &C.stat) int
fn C.fstatat(int, &char, &C.stat, int) int
fn C.fchmod(int, u32) int
fn C.geteuid() int
fn C.read(int, voidptr, uint) int
fn C.write(int, voidptr, uint) int
fn C.fsync(int) int
fn C.linkat(int, &char, int, &char, int) int
fn C.unlinkat(int, &char, int) int
fn C.close(int) int

fn read_image(path string) ![]u8 {
	fd := C.open(path.str, C.O_RDONLY | C.O_NONBLOCK | C.O_NOFOLLOW | C.O_CLOEXEC)
	if fd < 0 {
		return error('cannot open OVMF input: ${os.last_error()}')
	}
	defer { C.close(fd) }
	return read_image_fd(fd)
}

fn read_image_fd(fd int) ![]u8 {
	mut info := C.stat{}
	if C.fstat(fd, &info) != 0 || info.st_mode & 0o170000 != 0o100000
		|| info.st_size != image_bytes {
		return error('OVMF input must be a regular 528 KiB image')
	}
	mut data := []u8{len: image_bytes + 1}
	mut done := 0
	for done < data.len {
		count := C.read(fd, unsafe { &data[done] }, uint(data.len - done))
		if count < 0 && C.errno == C.EINTR {
			continue
		}
		if count < 0 {
			return os.error_posix()
		}
		if count == 0 {
			break
		}
		done += int(count)
	}
	if done != image_bytes {
		return error('OVMF input changed size while reading')
	}
	return data[..done]
}

fn publish(path string, data []u8) ! {
	// Link a fully written sibling file only after its bytes are durable. A
	// concurrent writer, symlink or existing image can never be replaced.
	absolute := os.abs_path(path)
	parent := os.dir(absolute)
	name := os.file_name(absolute)
	directory := C.open(parent.str, C.O_RDONLY | C.O_DIRECTORY | C.O_CLOEXEC)
	if directory < 0 {
		return error('cannot open firmware output directory: ${os.last_error()}')
	}
	defer { C.close(directory) }
	mut info := C.stat{}
	if C.fstat(directory, &info) != 0 || info.st_uid != u32(C.geteuid()) || info.st_mode & 0o022 != 0 {
		return error('firmware output directory must be owned by the caller and protected from other writers')
	}
	publish_at(directory, name, data, 0o600, absolute)!
}

fn flush(fd int) ! {
	for C.fsync(fd) != 0 {
		if C.errno != C.EINTR { return os.error_posix() }
	}
}

fn publish_at(directory int, name string, data []u8, mode u32, path string) ! {
	temp := '.vinix-boot-next-' + rand.bytes(16)!.hex()
	fd := C.openat(directory, temp.str, C.O_WRONLY | C.O_CREAT | C.O_EXCL | C.O_NOFOLLOW | C.O_CLOEXEC, 0o600)
	if fd < 0 {
		return error('cannot create private firmware image: ${os.last_error()}')
	}
	mut removed := false
	defer {
		C.close(fd)
		if !removed && C.unlinkat(directory, temp.str, 0) != 0 {
			eprintln('cannot remove ${temp}: ${os.last_error()}')
		}
	}
	if C.fchmod(fd, mode) != 0 {
		return os.error_posix()
	}
	mut done := 0
	for done < data.len {
		count := C.write(fd, unsafe { &data[done] }, uint(data.len - done))
		if count < 0 && C.errno == C.EINTR {
			continue
		}
		if count <= 0 {
			return error('cannot write private firmware image: ${os.last_error()}')
		}
		done += int(count)
	}
	flush(fd)!
	if C.linkat(directory, temp.str, directory, name.str, 0) != 0 {
		if C.errno == C.EEXIST {
			return error('firmware output path already exists')
		}
		return error('cannot publish firmware output: ${os.last_error()}')
	}
	if C.unlinkat(directory, temp.str, 0) != 0 {
		return error('published ${path}, but could not remove ${temp}: ${os.last_error()}')
	}
	removed = true
	flush(directory) or { return error('published ${path}, but could not flush its directory: ${err.msg()}') }
}
