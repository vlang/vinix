// SPDX-License-Identifier: GPL-2.0-or-later
module vmcore

import devcore
import os

#include <errno.h>
#include <fcntl.h>
#include <sys/stat.h>
#include <unistd.h>

fn copy_vm_input(pin devcore.Pin, destination string, mode u32) ! {
	source := C.open(&char(pin.path.str), C.O_RDONLY | C.O_CLOEXEC, 0)
	if source < 0 { return error('open VM input ${pin.path}: ${os.last_error()}') }
	defer { C.close(source) }
	target := C.open(&char(destination.str), C.O_WRONLY | C.O_CREAT | C.O_EXCL | C.O_CLOEXEC,
		0o600)
	if target < 0 { return error('create VM input ${destination}: ${os.last_error()}') }
	mut target_open := true
	mut complete := false
	defer {
		if target_open { C.close(target) }
		if !complete { os.rm(destination) or {} }
	}
	// Batch disk writes while keeping memory independent of the installer ISO's size.
	mut buffer := [65536]u8{}
	for {
		count := C.read(source, &buffer[0], buffer.len)
		if count < 0 {
			if C.errno == C.EINTR { continue }
			return error('read VM input ${pin.path}: ${os.last_error()}')
		}
		if count == 0 { break }
		mut offset := 0
		for offset < count {
			written := C.write(target, unsafe { &buffer[offset] }, count - offset)
			if written < 0 {
				if C.errno == C.EINTR { continue }
				return error('write VM input ${destination}: ${os.last_error()}')
			}
			if written == 0 { return error('short VM input write: ${destination}') }
			offset += int(written)
		}
	}
	if C.fchmod(target, mode) != 0 { return error('set VM input mode ${destination}: ${os.last_error()}') }
	closed := C.close(target)
	target_open = false
	if closed != 0 { return error('close VM input ${destination}: ${os.last_error()}') }
	devcore.verify(devcore.Pin{destination, pin.sha256})!
	complete = true
}
