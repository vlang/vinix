// SPDX-License-Identifier: GPL-2.0-or-later
module activitygroupio

import os

fn test_disk_bytes_accepts_empty_and_aggregates_distinct_devices() {
	assert parse_disk_stat('')? == DiskBytes{}
	assert parse_disk_stat('254:0 rbytes=4096 wbytes=0 rios=1 wios=0\n254:16 rbytes=0 wbytes=8192 rios=0 wios=2\n')? ==
		DiskBytes{ read: 4096, write: 8192 }
	mut full := ''
	for device in 0 .. disk_stat_devices {
		full += '4095:${1048575 - device} rbytes=1 wbytes=2 rios=18446744073709551615 wios=18446744073709551615\n'
	}
	assert parse_disk_stat(full)? == DiskBytes{ read: disk_stat_devices, write: 2 * disk_stat_devices }
	assert parse_disk_stat(full + '0:0 rbytes=0 wbytes=0 rios=0 wios=0\n') == none
}

fn test_disk_bytes_refuses_invalid_incomplete_and_overflowing_snapshots() {
	for invalid in ['\n', '8:0 rbytes=1 wbytes=2 rios=3 wios=4',
		'4096:0 rbytes=0 wbytes=0 rios=0 wios=0\n', '8:1048576 rbytes=0 wbytes=0 rios=0 wios=0\n',
		'8:0 rbytes=-1 wbytes=2 rios=3 wios=4\n', '8:0 rbytes=1 wbytes=2 rios=3 wios=4 extra=5\n',
		'8:0 rbytes=1 wbytes=2 rios=3\n', '8:0 rbytes=1 wbytes=2 rbytes=3 wios=4\n',
		'8:0 rbytes=18446744073709551616 wbytes=0 rios=0 wios=0\n',
		'8:0 rbytes=0 wbytes=18446744073709551615 rios=0 wios=0\n8:1 rbytes=0 wbytes=1 rios=0 wios=1\n',
		'8:0 rbytes=1 wbytes=2 rios=3 wios=4\n08:0 rbytes=2 wbytes=3 rios=4 wios=5\n'] {
		assert parse_disk_stat(invalid) == none
	}
}

fn test_disk_bytes_checks_the_control_device_and_buffer_size() ! {
	root := os.join_path(os.temp_dir(), 'vinix-group-disk-${os.getpid()}')
	os.mkdir(root)!
	defer { os.rmdir_all(root) or {} }
	path := root + '/io.stat'
	os.write_file(path, '1:0 rbytes=4096 wbytes=8192 rios=1 wios=2\n')!
	device := u64(os.stat(path)!.dev)
	directory := open_directory(root)
	assert directory >= 0
	defer { C.close(directory) }
	mut buffer := [disk_stat_read_limit]u8{}
	assert disk_bytes(directory, device, false, &buffer[0], buffer.len)? == DiskBytes{ read: 4096, write: 8192 }
	assert disk_bytes(directory, device + 1, false, &buffer[0], buffer.len) == none
	assert disk_bytes(directory, device, false, &buffer[0], buffer.len - 1) == none
}
