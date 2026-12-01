// SPDX-License-Identifier: GPL-2.0-or-later
module volumecli

#include <sys/stat.h>

fn C.S_ISDIR(u32) i32

fn managed_device_name(device &char) ?&char {
	length := C.strlen(device)
	if length < 6 || length > 36 { return none }
	unsafe {
		bytes := &u8(device)
		if bytes[0] != `/` || bytes[1] != `d` || bytes[2] != `e` || bytes[3] != `v`
			|| bytes[4] != `/` || bytes[5] < `a` || bytes[5] > `z` {
			return none
		}
		for at in 6 .. int(length) {
			byte := bytes[at]
			if !(byte >= `a` && byte <= `z`) && !(byte >= `0` && byte <= `9`) && byte != `-` {
				return none
			}
		}
		return device + 5
	}
}

fn open_managed_disk(name &char, access i32) i32 {
	dir := open_managed_dev()
	if dir < 0 { return -1 }
	defer { C.close(dir) }
	return open_managed_block(dir, name, access)
}

fn open_managed_dev() i32 {
	dir := C.open(c'/dev', C.O_RDONLY | C.O_DIRECTORY | C.O_NOFOLLOW | C.O_CLOEXEC)
	if dir < 0 {
		C.perror(c'vinix-volume: open /dev')
		return -1
	}
	if !managed_directory(dir) {
		C.close(dir)
		plan_error(c'/dev must be controlled by root')
		return -1
	}
	return dir
}

fn managed_directory(fd i32) bool {
	mut info := C.stat{}
	return C.fstat(fd, unsafe { &info }) == 0 && C.S_ISDIR(info.st_mode) != 0
		&& info.st_uid == 0 && info.st_mode & 0o022 == 0
}

fn open_managed_block(dir i32, name &char, access i32) i32 {
	mut before := C.stat{}
	if C.fstatat(dir, name, unsafe { &before }, C.AT_SYMLINK_NOFOLLOW) != 0
		|| C.S_ISBLK(before.st_mode) == 0 || before.st_uid != 0 {
		plan_error(c'mapping review requires a root-owned block device directly under /dev')
		return -1
	}
	fd := C.openat(dir, name, access | C.O_NOFOLLOW | C.O_NONBLOCK | C.O_CLOEXEC)
	if fd < 0 {
		C.perror(c'vinix-volume: open disk')
		return -1
	}
	mut after := C.stat{}
	if C.fstat(fd, unsafe { &after }) != 0 || C.S_ISBLK(after.st_mode) == 0 || after.st_uid != 0
		|| after.st_dev != before.st_dev || after.st_ino != before.st_ino {
		C.close(fd)
		plan_error(c'the disk node changed while opening it')
		return -1
	}
	return fd
}

fn managed_map_valid(key &DiskKey, status &Status, request &Request) bool {
	return key.sector != 0 && status.disk_id != 0 && request.length != 0
		&& request.offset % key.sector == 0 && request.length % key.sector == 0
		&& request.offset <= key.bytes && request.length <= key.bytes - request.offset
		&& request.length <= u64(0x7fff_ffff_ffff_ffff)
		&& (request.flags == 1 || status.flags & 1 == 0)
}

@[direct_array_access]
fn managed_map_fingerprint(device &char, key &DiskKey, status &Status, request &Request, output &char) bool {
	mut record := [88]u8{}
	values := [u64(key.kind), key.bytes, key.sector, status.disk_id, status.flags, u64(request.slot),
		request.offset, request.length, request.flags]!
	for at, value in values { put_le(unsafe { &record[0] }, 8 * at, 8, value) }
	unsafe { C.memcpy(&record[72], &key.id[0], 16) }
	mut hash := unsafe { &DataSha256(C.alloca(sizeof(DataSha256))) }
	data_sha_init(mut hash)
	mut digest := [32]u8{}
	return data_sha_update(mut hash, unsafe { &u8(c'VINIXMAP1') }, 9)
		&& data_sha_update(mut hash, unsafe { &record[0] }, sizeof(record))
		&& data_sha_update(mut hash, unsafe { &u8(device) }, C.strlen(device))
		&& data_sha_finish(hash, unsafe { &digest }) && scrub_digest_text(unsafe { &digest }, output)
}

@[direct_array_access]
fn managed_map(argc i32, argv &&char, apply bool) i32 {
	if argc != if apply { 8 } else { 7 } { return usage() }
	unsafe {
		device := argv[2]
		name := managed_device_name(device) or { return plan_error(c'expected a direct /dev device path') }
		slot := decimal(argv[3]) or { return usage() }
		offset := decimal(argv[4]) or { return usage() }
		length := decimal(argv[5]) or { return usage() }
		readonly := C.strcmp(argv[6], c'ro') == 0
		if slot >= 64 || (!readonly && C.strcmp(argv[6], c'rw') != 0) { return usage() }
		if apply && C.strlen(argv[7]) != 64 {
			return plan_error(c'expected a mapping review fingerprint')
		}
		request := Request{ slot: u32(slot), offset: offset, length: length, flags: u64(readonly) }
		fd := open_managed_disk(name, if apply && !readonly { C.O_RDWR } else { C.O_RDONLY })
		if fd < 0 { return 1 }
		defer { C.close(fd) }
		mut key := &DiskKey(C.alloca(sizeof(DiskKey)))
		mut status := &Status(C.alloca(sizeof(Status)))
		*key = DiskKey{}
		*status = Status{}
		if !probe_disk(fd, mut key, mut status) { return 1 }
		if !managed_map_valid(key, status, &request) {
			return plan_error(c'invalid or unavailable mapping geometry or mode')
		}
		mut fingerprint := [65]char{}
		if !managed_map_fingerprint(device, key, status, &request, &fingerprint[0]) {
			return plan_error(c'cannot fingerprint the mapping')
		}
		if apply {
			if C.strcmp(argv[7], &fingerprint[0]) != 0 {
				return plan_error(c'mapping differs from the review')
			}
			if C.ioctl(fd, u64(0x56560001), &request) != 0 {
				C.perror(c'vinix-volume: create reviewed mapping')
				return 1
			}
			return finish_bundle_report(C.printf(c'/dev/mapper/vinix%u\n', request.slot) >= 0)
		}
		mut identity := [41]char{}
		disk_identity(key, &identity[0])
		return finish_bundle_report(C.printf(c'format=VINIXMAP1 device=%s identity=%s disk=%lu disk_bytes=%lu sector=%lu slot=%u offset=%lu bytes=%lu mode=%s\nfingerprint=%s\n',
			device, &identity[0], status.disk_id, key.bytes, key.sector, request.slot, request.offset,
			request.length, argv[6], &fingerprint[0]) >= 0)
	}
}
