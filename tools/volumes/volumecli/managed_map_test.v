// SPDX-License-Identifier: GPL-2.0-or-later
module volumecli

import crypto.sha256

fn reviewed_fingerprint(path &char, key DiskKey, status Status, request Request) string {
	mut result := [65]char{}
	assert managed_map_fingerprint(path, &key, &status, &request, &result[0])
	return unsafe { tos(&u8(&result[0]), 64).clone() }
}

fn test_mapping_fingerprint_binds_disk_node_and_requested_change() {
	key := DiskKey{
		bytes:  4194304
		sector: 512
		kind:   1
		id:     [u8(1), 2, 3, 4, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0]!
	}
	status := Status{ disk_id: 12, flags: 4 }
	request := Request{ slot: 7, offset: 1048576, length: 512, flags: 1 }
	base := reviewed_fingerprint(c'/dev/vda', key, status, request)
	mut data := 'VINIXMAP1'.bytes()
	for field in [u64(1), 4194304, 512, 12, 4, 7, 1048576, 512, 1] {
		for shift in 0 .. 8 { data << u8(field >> (8 * shift)) }
	}
	data << [u8(1), 2, 3, 4]
	data << []u8{len: 12}
	data << '/dev/vda'.bytes()
	assert base == sha256.hexhash(data.bytestr())
	assert base != reviewed_fingerprint(c'/dev/vdb', key, status, request)
	assert base != reviewed_fingerprint(c'/dev/vda', DiskKey{ ...key, bytes: key.bytes * 2 }, status, request)
	assert base != reviewed_fingerprint(c'/dev/vda', key, Status{ ...status, disk_id: 13 }, request)
	assert base != reviewed_fingerprint(c'/dev/vda', key, status, Request{ ...request, flags: 0 })
	assert base != reviewed_fingerprint(c'/dev/vda', key, status, Request{ ...request, slot: 8 })
	assert base != reviewed_fingerprint(c'/dev/vda', key, status, Request{ ...request, offset: 0 })
	assert base != reviewed_fingerprint(c'/dev/vda', key, status, Request{ ...request, length: 1024 })
	assert managed_map_valid(&key, &status, &request)
	assert !managed_map_valid(&key, &status, &Request{ ...request, offset: 513 })
	assert !managed_map_valid(&key, &status, &Request{ ...request, length: key.bytes })
	assert !managed_map_valid(&key, &Status{ ...status, flags: 5 }, &Request{ ...request, flags: 0 })
}

fn test_device_path_is_one_leaf() {
	for value in ['/dev/vda', '/dev/nvme0n1', '/dev/sd0'] {
		leaf := managed_device_name(value.str) or { panic('rejected canonical device path') }
		assert unsafe { cstring_to_vstring(leaf) } == value[5..]
	}
	for value in ['/dev', '/dev/', '/dev/../foo', '/dev/mapper/vinix0', '/dev//sda', '/tmp/sda',
		'/dev/sda\n', '/dev/sda name', '/dev/-vda'] {
		assert managed_device_name(value.str) == none
	}
	assert open_managed_disk(c'null', C.O_RDONLY) < 0
}

fn change_digest(path &char, change VolumeChange) string {
	mut result := [65]char{}
	assert managed_change_fingerprint(path, &change, &result[0])
	return unsafe { tos(&u8(&result[0]), 64).clone() }
}

fn test_guarded_change_fingerprint_binds_boot_geometry_and_operation() {
	state := VolumeChangeState{
		boot_low:   1
		boot_high:  2
		disk_id:    3
		start:      4096
		bytes:      1024
		sector:     512
		flags:      65
		slot:       4
		generation: 5
	}
	change := VolumeChange{ operation: guarded_volume_grow, length: 2048, state: state }
	path := c'/dev/mapper/vinix4'
	base := change_digest(path, change)
	mut data := 'VINIXCHG1'.bytes()
	for field in [u64(1), 2048, 1, 2, 3, 4096, 1024, 512, 65, 4, 5] {
		for shift in 0 .. 8 { data << u8(field >> (8 * shift)) }
	}
	data << '/dev/mapper/vinix4'.bytes()
	assert base == sha256.hexhash(data.bytestr())
	assert change_digest(c'/dev/mapper/vinix5', change) != base
	assert change_digest(path, VolumeChange{ ...change, operation: guarded_volume_remove, length: 0 }) != base
	assert change_digest(path, VolumeChange{ ...change, length: 4096 }) != base
	for alternative in [
		VolumeChangeState{ ...state, boot_low: 9 },
		VolumeChangeState{ ...state, boot_high: 9 },
		VolumeChangeState{ ...state, disk_id: 9 },
		VolumeChangeState{ ...state, start: 512 },
		VolumeChangeState{ ...state, bytes: 512 },
		VolumeChangeState{ ...state, sector: 1024 },
		VolumeChangeState{ ...state, flags: 64 },
		VolumeChangeState{ ...state, slot: 9 },
		VolumeChangeState{ ...state, generation: 9 },
	] {
		assert change_digest(path, VolumeChange{ ...change, state: alternative }) != base
	}
	assert managed_change_valid(&change, 4)
	assert !managed_change_valid(&change, 5)
	assert !managed_change_valid(&VolumeChange{ ...change, length: 1024 }, 4)
	assert !managed_change_valid(&VolumeChange{ ...change, length: 2049 }, 4)
	assert !managed_change_valid(&VolumeChange{ ...change, length: u64(-1) }, 4)
	assert !managed_change_valid(&VolumeChange{ ...change, operation: guarded_volume_remove }, 4)
}

fn test_mapper_path_requires_canonical_live_slot() {
	assert (managed_mapper_slot(c'/dev/mapper/vinix0') or { 99 }) == 0
	assert (managed_mapper_slot(c'/dev/mapper/vinix63') or { 99 }) == 63
	for path in ['/dev/mapper/vinix', '/dev/mapper/vinix64', '/dev/mapper/vinix00',
		'/dev/mapper/vinix0/', '/dev//mapper/vinix4', '/dev/vinix0', '/dev/mapper/vinix-1'] {
		assert managed_mapper_slot(path.str) == none
	}
}
