// SPDX-License-Identifier: GPL-2.0-or-later
module diagnosticlog

#include <errno.h>
#include <fcntl.h>
#include <unistd.h>

const boot_id_length = 36

pub fn valid_boot_id(id string) bool {
	if id.len != boot_id_length || id[14] != `4` || id[19] !in [`8`, `9`, `a`, `b`]! {
		return false
	}
	for index, byte in id {
		if index == 8 || index == 13 || index == 18 || index == 23 {
			if byte != `-` { return false }
		} else if !(byte >= `0` && byte <= `9`) && !(byte >= `a` && byte <= `f`) {
			return false
		}
	}
	return true
}

pub fn current_boot_id() !string {
	fd := C.open(c'/proc/sys/kernel/random/boot_id', C.O_RDONLY | C.O_NOFOLLOW | C.O_NONBLOCK | C.O_CLOEXEC, 0)
	if fd < 0 { return error('kernel boot identifier is unavailable') }
	defer { C.close(fd) }
	mut bytes := [boot_id_length + 2]u8{}
	mut used := 0
	for used < bytes.len {
		count := C.read(fd, unsafe { &bytes[used] }, u32(bytes.len - used))
		if count < 0 && C.errno == C.EINTR { continue }
		if count < 0 { return error('cannot read the kernel boot identifier') }
		if count == 0 { break }
		used += int(count)
	}
	id := unsafe { tos(&bytes[0], boot_id_length) }
	if used != boot_id_length + 1 || bytes[boot_id_length] != `\n` || !valid_boot_id(id) {
		return error('invalid kernel boot identifier')
	}
	return id.clone()
}
