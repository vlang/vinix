// SPDX-License-Identifier: GPL-2.0-or-later
module activitygroupio

import os

fn test_cpu_times_keep_the_counters_bound_to_the_verified_group() ! {
	root := os.join_path(os.temp_dir(), 'vinix-group-cpu-${os.getpid()}')
	os.mkdir(root)!
	defer { os.rmdir_all(root) or {} }
	path := root + '/cpu.stat'
	os.write_file(path, 'usage_usec 4250000\nuser_usec 4000000\nsystem_usec 250000\nnr_periods 29\nthrottled_usec 1750000\n')!
	device := u64(os.stat(path)!.dev)
	directory := open_directory(root)
	assert directory >= 0
	defer { C.close(directory) }
	mut buffer := [256]u8{}
	measured := cpu_times(directory, device, false, &buffer[0])
	assert measured.usage_ns? == 4_250_000_000 && measured.throttled_ns? == 1_750_000_000
	assert measured.user_ns? == 4_000_000_000 && measured.system_ns? == 250_000_000
	assert measured.periods_elapsed? == 29
	assert cpu_times(directory, device + 1, false, &buffer[0]) == CpuTimes{}
	assert cpu_times(directory, device, true, &buffer[0]) == CpuTimes{}
	os.write_file(root + '/cpu.max', 'max 100000\n')!
	assert cpu_times(directory, device, true, &buffer[0]) == measured
	os.write_file(path, 'usage_usec 42\n')!
	legacy := cpu_times(directory, device, false, &buffer[0])
	assert legacy.usage_ns? == 42000 && legacy.throttled_ns == none
	assert legacy.user_ns == none && legacy.system_ns == none
	assert legacy.periods_elapsed == none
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

fn test_cpu_stat_periods_distinguish_zero_from_absent_or_malformed_counts() {
	assert cpu_stat_counter('nr_periods 0\n', 'nr_periods ')? == 0
	assert cpu_stat_counter('nr_periods 18446744073709551615\n', 'nr_periods ')? == max_u64
	for invalid in ['', 'nr_periods -1\n', 'nr_periods  7\n', 'nr_periods 7 8\n', 'nr_periods 7',
		'nr_periods 7\nnr_periods 8\n', 'nr_periods 18446744073709551616\n']! {
		assert cpu_stat_counter(invalid, 'nr_periods ') == none, invalid
	}
}

fn test_cpu_stat_times_distinguish_zero_from_missing_and_invalid_fields() {
	assert cpu_stat_time('user_usec 0\nsystem_usec 7\n', 'user_usec ')? == 0
	assert cpu_stat_time('user_usec 0\nsystem_usec 7\n', 'system_usec ')? == 7000
	for invalid in ['', '-1', '7 8', ' 7', '18446744073709551616', '18446744073709552']! {
		stat := 'user_usec ${invalid}\nsystem_usec 0\n'
		assert cpu_stat_time(stat, 'user_usec ') == none
		assert cpu_stat_time(stat, 'system_usec ')? == 0
	}
	assert cpu_stat_time('user_usec 7\nuser_usec 8\n', 'user_usec ') == none
	assert cpu_stat_time('system_usec 7', 'system_usec ') == none
}

fn test_cpu_limit_reads_only_the_verified_control_and_distinguishes_max() ! {
	root := os.join_path(os.temp_dir(), 'vinix-group-cpu-limit-${os.getpid()}')
	os.mkdir(root)!
	defer { os.rmdir_all(root) or {} }
	directory := open_directory(root)
	assert directory >= 0
	defer { C.close(directory) }
	device := u64(os.stat(root)!.dev)
	mut buffer := [64]u8{}
	assert cpu_limit(directory, device, &buffer[0]) == none
	path := root + '/cpu.max'
	os.write_file(path, '250000 100000\n')!
	limit := cpu_limit(directory, device, &buffer[0])?
	assert limit.quota_us? == 250000 && limit.period_us == 100000
	assert cpu_limit(directory, device + 1, &buffer[0]) == none
	os.write_file(path, 'max 250000\n')!
	unlimited := cpu_limit(directory, device, &buffer[0])?
	assert unlimited.quota_us == none && unlimited.period_us == 250000
	os.rename(path, path + '.moved')!
	os.symlink(path + '.moved', path)!
	assert cpu_limit(directory, device, &buffer[0]) == none
}

fn test_cpu_limit_rejects_noncanonical_or_unsupported_fields() {
	for invalid in ['', 'max\n', 'max 100000', 'max  100000\n', 'max 999\n', 'max 1000001\n',
		'max 18446744073709551616\n', 'max 100000 500\n', 'max 100000\nextra\n', '-1 100000\n',
		'0 100000\n', '999 100000\n', '18446744073709552 100000\n', '18446744073709551616 100000\n',
		' 1000 100000\n', '1000\t100000\n', '1000 100000 \n']! {
		assert parse_cpu_limit(invalid) == none, invalid
	}
}
