// SPDX-License-Identifier: GPL-2.0-or-later
module airdrop

import crypto.rand
import encoding.utf8
import os

#include <sys/stat.h>

fn C.fstat(int, &C.stat) int
fn C.openat(int, &char, int, int) int
fn C.linkat(int, &char, int, &char, int) int
fn C.unlinkat(int, &char, int) int
fn C.fsync(int) int

const name_limit = 220
pub const max_file_size = u64(32) * 1024 * 1024 * 1024

fn valid_filename(name string) bool {
	if name == '' || name.len > name_limit || name in ['.', '..'] || name.contains_any('/\\')
		|| !utf8.validate_str(name) {
		return false
	}
	for r in name.runes_iterator() {
		if r < 32 || r in 127 .. 160 || r in 0x202a .. 0x202f || r in 0x2066 .. 0x206a {
			return false
		}
	}
	return true
}

fn open_source(path string) !(int, u64) {
	fd := C.open(&char(path.str), C.O_RDONLY | C.O_NONBLOCK | C.O_CLOEXEC)
	if fd < 0 {
		return error('Could not open the selected file.')
	}
	mut info := C.stat{}
	if unsafe { C.fstat(fd, &info) } != 0 || info.st_mode & C.S_IFMT != C.S_IFREG
		|| info.st_size < 0 || u64(info.st_size) > max_file_size {
		C.close(fd)
		return error('Choose a regular file of up to 32 GiB.')
	}
	return fd, u64(info.st_size)
}

fn read_file(fd int, mut data []u8) ! {
	mut done := 0
	for done < data.len {
		n := unsafe { C.read(fd, &u8(data.data) + done, uint(data.len - done)) }
		if n < 0 && C.errno == C.EINTR {
			continue
		}
		if n <= 0 {
			return error('The selected file changed or could not be read.')
		}
		done += int(n)
	}
}

fn write_file(fd int, data []u8) ! {
	mut done := 0
	for done < data.len {
		n := unsafe { C.write(fd, &u8(data.data) + done, uint(data.len - done)) }
		if n < 0 && C.errno == C.EINTR {
			continue
		}
		if n <= 0 {
			return error('Could not write the file. Check the available disk space.')
		}
		done += int(n)
	}
}

fn make_partial(dir int) !(int, string) {
	random := rand.bytes(16)!
	defer { unsafe { random.free() } }
	suffix := random.hex()
	defer { unsafe { suffix.free() } }
	name := '.vinix-airdrop-${suffix}.part'
	fd := C.openat(dir, &char(name.str), C.O_WRONLY | C.O_CREAT | C.O_EXCL | C.O_CLOEXEC, 0o600)
	if fd < 0 {
		unsafe { name.free() }
		return error('Could not create a file in the receive folder.')
	}
	return fd, name
}

fn save_partial(dir int, partial string, folder string, name string) !string {
	ext := os.file_ext(name)
	stem := unsafe { name[..name.len - ext.len] }
	for copy_number in 0 .. 1000 {
		candidate := if copy_number == 0 { name.clone() } else { '${stem} (${copy_number})${ext}' }
		defer { unsafe { candidate.free() } }
		if C.linkat(dir, &char(partial.str), dir, &char(candidate.str), 0) == 0 {
			return os.join_path(folder, candidate)
		}
		if C.errno != C.EEXIST {
			return error('Could not save the completed file in the receive folder.')
		}
	}
	return error('Too many files with that name in the receive folder.')
}
