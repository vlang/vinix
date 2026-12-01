// SPDX-License-Identifier: GPL-2.0-or-later
module volumecli

const guarded_volume_change = u64(0x56560007)
const guarded_volume_grow = u64(1)
const guarded_volume_remove = u64(2)

struct VolumeChangeState {
mut:
	boot_low   u64
	boot_high  u64
	disk_id    u64
	start      u64
	bytes      u64
	sector     u64
	flags      u64
	slot       u64
	generation u64
}

struct VolumeChange {
mut:
	version   u64 = 1
	operation u64
	length    u64
	state     VolumeChangeState
}

fn managed_mapper_slot(device &char) ?u64 {
	prefix_length := C.strlen(c'/dev/mapper/vinix')
	length := C.strlen(device)
	if length <= prefix_length || length > prefix_length + 2
		|| C.memcmp(device, c'/dev/mapper/vinix', prefix_length) != 0 {
		return none
	}
	unsafe {
		if length == prefix_length + 2 && u8(device[prefix_length]) == `0` { return none }
		slot := decimal(device + prefix_length)?
		if slot >= 64 { return none }
		return slot
	}
}

fn open_managed_mapper(device &char) i32 {
	dev := open_managed_dev()
	if dev < 0 { return -1 }
	defer { C.close(dev) }
	dir := C.openat(dev, c'mapper', C.O_RDONLY | C.O_DIRECTORY | C.O_NOFOLLOW | C.O_CLOEXEC)
	if dir < 0 {
		C.perror(c'vinix-volume: open /dev/mapper')
		return -1
	}
	defer { C.close(dir) }
	if !managed_directory(dir) {
		plan_error(c'/dev/mapper must be controlled by root')
		return -1
	}
	return open_managed_block(dir, unsafe { device + C.strlen(c'/dev/mapper/') }, C.O_RDONLY)
}

fn managed_change_valid(change &VolumeChange, slot u64) bool {
	state := &change.state
	if change.version != 1 || (state.boot_low == 0 && state.boot_high == 0)
		|| state.slot != slot || state.disk_id == 0 || state.generation == 0
		|| state.sector == 0 || state.bytes == 0 || state.flags & ~u64(65) != 0 {
		return false
	}
	if change.operation == guarded_volume_grow {
		return change.length > state.bytes && change.length % state.sector == 0
			&& change.length <= u64(0x7fff_ffff_ffff_ffff)
	}
	return change.operation == guarded_volume_remove && change.length == 0
}

@[direct_array_access]
fn managed_change_fingerprint(device &char, change &VolumeChange, output &char) bool {
	state := &change.state
	values := [change.operation, change.length, state.boot_low, state.boot_high, state.disk_id,
		state.start, state.bytes, state.sector, state.flags, state.slot, state.generation]!
	mut record := [88]u8{}
	for at, value in values { put_le(unsafe { &record[0] }, 8 * at, 8, value) }
	mut hash := unsafe { &DataSha256(C.alloca(sizeof(DataSha256))) }
	data_sha_init(mut hash)
	mut digest := [32]u8{}
	return data_sha_update(mut hash, unsafe { &u8(c'VINIXCHG1') }, 9)
		&& data_sha_update(mut hash, unsafe { &record[0] }, sizeof(record))
		&& data_sha_update(mut hash, unsafe { &u8(device) }, C.strlen(device))
		&& data_sha_finish(hash, unsafe { &digest }) && scrub_digest_text(unsafe { &digest }, output)
}

@[direct_array_access]
fn managed_change(argc i32, argv &&char, apply bool, grow bool) i32 {
	first_extra := if grow { 4 } else { 3 }
	if argc != first_extra + int(apply) { return usage() }
	unsafe {
		device := argv[2]
		slot := managed_mapper_slot(device) or {
			return plan_error(c'expected a canonical /dev/mapper/vinixN path')
		}
		length := if grow { decimal(argv[3]) or { return usage() } } else { u64(0) }
		if apply && C.strlen(argv[first_extra]) != 64 {
			return plan_error(c'expected a mapping review fingerprint')
		}
		fd := open_managed_mapper(device)
		if fd < 0 { return 1 }
		defer { C.close(fd) }
		mut change := &VolumeChange(C.alloca(sizeof(VolumeChange)))
		*change = VolumeChange{}
		if C.ioctl(fd, guarded_volume_change, change) != 0 {
			C.perror(c'vinix-volume: guarded mapping status')
			return 1
		}
		change.operation = if grow { guarded_volume_grow } else { guarded_volume_remove }
		change.length = length
		if !managed_change_valid(change, slot) {
			return plan_error(c'invalid mapping or requested growth')
		}
		mut fingerprint := [65]char{}
		if !managed_change_fingerprint(device, change, &fingerprint[0]) {
			return plan_error(c'cannot fingerprint the mapping change')
		}
		if apply {
			if C.strcmp(argv[first_extra], &fingerprint[0]) != 0 {
				return plan_error(c'mapping change differs from the review')
			}
			if C.ioctl(fd, guarded_volume_change, change) != 0 {
				C.perror(c'vinix-volume: apply reviewed mapping change')
				return 1
			}
			return 0
		}
		state := &change.state
		operation := if grow { &char(c'grow') } else { &char(c'remove') }
		mode := if state.flags & 1 != 0 { &char(c'ro') } else { &char(c'rw') }
		return finish_bundle_report(C.printf(c'format=VINIXCHG1 device=%s operation=%s disk=%lu slot=%lu generation=%lu offset=%lu bytes=%lu sector=%lu mode=%s encrypted=%lu target_bytes=%lu\nfingerprint=%s\n',
			device, operation, state.disk_id, state.slot,
			state.generation, state.start, state.bytes, state.sector, mode, state.flags >> 6, length,
			&fingerprint[0]) >= 0)
	}
}
