// SPDX-License-Identifier: GPL-2.0-or-later
module activitygroupio

import os

fn test_cpu_times_keep_both_counters_bound_to_the_verified_group() ! {
	root := os.join_path(os.temp_dir(), 'vinix-group-cpu-${os.getpid()}')
	os.mkdir(root)!
	defer { os.rmdir_all(root) or {} }
	path := root + '/cpu.stat'
	os.write_file(path, 'usage_usec 4250000\nthrottled_usec 1750000\n')!
	device := u64(os.stat(path)!.dev)
	directory := open_directory(root)
	assert directory >= 0
	defer { C.close(directory) }
	mut buffer := [256]u8{}
	measured := cpu_times(directory, device, false, &buffer[0])
	assert measured.usage_ns? == 4_250_000_000 && measured.throttled_ns? == 1_750_000_000
	assert cpu_times(directory, device + 1, false, &buffer[0]) == CpuTimes{}
	assert cpu_times(directory, device, true, &buffer[0]) == CpuTimes{}
	os.write_file(root + '/cpu.max', 'max 100000\n')!
	assert cpu_times(directory, device, true, &buffer[0]) == measured
	os.write_file(path, 'usage_usec 42\n')!
	legacy := cpu_times(directory, device, false, &buffer[0])
	assert legacy.usage_ns? == 42000 && legacy.throttled_ns == none
	os.write_file(path, 'usage_usec 42\nthrottled_usec 0\n')!
	assert cpu_times(directory, device, false, &buffer[0]).throttled_ns? == 0
	os.write_file(path, 'usage_usec 42\nthrottled_usec 7\nthrottled_usec 8\n')!
	assert cpu_times(directory, device, false, &buffer[0]) == legacy
	os.write_file(path, 'usage_usec 42\nthrottled_usec 7')!
	assert cpu_times(directory, device, false, &buffer[0]) == legacy
	os.rename(path, path + '.renamed')!
	os.symlink(path + '.renamed', path)!
	assert cpu_times(directory, device, false, &buffer[0]) == CpuTimes{}
}
