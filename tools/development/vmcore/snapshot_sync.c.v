// SPDX-License-Identifier: GPL-2.0-or-later
module vmcore

import os

#include <errno.h>
#include <fcntl.h>
#include <sys/stat.h>
#include <unistd.h>

enum SnapshotSyncKind {
	file
	directory
}

type SnapshotSync = fn (string, SnapshotSyncKind) !

fn sync_snapshot_path(path string, kind SnapshotSyncKind) ! {
	flags := C.O_RDONLY | C.O_CLOEXEC | C.O_NOFOLLOW | C.O_NONBLOCK
	fd := C.open(path.str, flags | if kind == .directory { C.O_DIRECTORY } else { 0 })
	if fd < 0 { return error('open snapshot path ${path}: ${os.last_error()}') }
	defer { C.close(fd) }
	if kind == .file {
		mut info := C.stat{}
		if C.fstat(fd, &info) != 0 || info.st_mode & C.S_IFMT != C.S_IFREG {
			return error('snapshot path must be a regular file: ${path}')
		}
	}
	for C.fsync(fd) != 0 {
		if C.errno != C.EINTR { return error('sync snapshot path ${path}: ${os.last_error()}') }
	}
}
