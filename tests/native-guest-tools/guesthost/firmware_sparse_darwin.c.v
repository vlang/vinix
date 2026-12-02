// SPDX-License-Identifier: GPL-2.0-or-later
module guesthost

#include <fcntl.h>
#include <sys/stat.h>

@[typedef]
struct C.fpunchhole_t {
	fp_flags  u32
	reserved  u32
	fp_offset i64
	fp_length i64
}

fn C.fcntl(int, int, ...) int

fn preserve_firmware_holes(fd int, holes []FirmwareHole) ! {
	if holes.len == 0 { return }
	mut info := C.stat{}
	if C.fstat(fd, &info) != 0 || info.st_blksize <= 0 {
		return error('cannot inspect private firmware image')
	}
	block := i64(info.st_blksize)
	for hole in holes {
		// Only complete blocks entirely within bytes skipped by the copy.
		padding := (block - hole.start % block) % block
		remaining := hole.end - hole.start - padding
		if remaining < block { continue }
		range := C.fpunchhole_t{
			fp_offset: hole.start + padding
			fp_length: remaining - remaining % block
		}
		// APFS can materialize seek-created gaps when it flushes the file.
		for C.fcntl(fd, C.F_PUNCHHOLE, &range) != 0 {
			if C.errno == C.EINTR { continue }
			if C.errno == C.ENOTSUP || C.errno == C.EOPNOTSUPP || C.errno == C.ENOTTY { return }
			return error('cannot preserve sparse firmware image')
		}
	}
}
