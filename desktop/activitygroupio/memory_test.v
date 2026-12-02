// SPDX-License-Identifier: GPL-2.0-or-later
module activitygroupio

import os

fn test_pressure_snapshot_reports_optional_peak_without_reading_memory_peak() ! {
	root := os.join_path(os.temp_dir(), 'vinix-group-memory-peak-${os.getpid()}')
	os.mkdir(root)!
	defer { os.rmdir_all(root) or {} }
	path := root + '/resource.pressure'
	legacy_snapshot := 'level normal\nmemory_current 0\nmemory_high 1024\ncpu_throttled_events 2\nio_throttled_events 3\n'
	os.write_file(root + '/memory.peak', '8192\n')!
	os.write_file(path, legacy_snapshot)!
	directory := open_directory(root)
	assert directory >= 0
	defer { C.close(directory) }
	device := u64(os.stat(root)!.dev)
	mut buffer := [768]u8{}
	assert pressure_snapshot(directory, device, &buffer[0])?.memory_peak_bytes == none
	for invalid in ['memory_peak -1\n', 'memory_peak 0', 'memory_peak 1\nmemory_peak 2\n',
		'memory_peak 1 extra\n', 'memory_peak 18446744073709551616\n']! {
		os.write_file(path, legacy_snapshot + invalid)!
		snapshot := pressure_snapshot(directory, device, &buffer[0])
		if invalid.ends_with('\n') {
			assert snapshot?.memory_peak_bytes == none
			assert snapshot?.memory_bytes? == 0 && snapshot?.memory.high_bytes? == 1024
			assert snapshot?.summary?.cpu_throttles == 2
		} else {
			assert snapshot == none
		}
	}
	os.write_file(path, legacy_snapshot + 'memory_peak 0\n')!
	assert pressure_snapshot(directory, device, &buffer[0])?.memory_peak_bytes? == 0
	os.write_file(path, legacy_snapshot + 'memory_peak 18446744073709551615\n')!
	assert pressure_snapshot(directory, device, &buffer[0])?.memory_peak_bytes? == max_u64
	assert pressure_snapshot(directory, device + 1, &buffer[0]) == none
	os.rename(path, path + '.moved')!
	os.symlink(path + '.moved', path)!
	assert pressure_snapshot(directory, device, &buffer[0]) == none
}

fn test_pressure_snapshot_reads_swap_limit_denials_independently() ! {
	root := os.join_path(os.temp_dir(), 'vinix-group-swap-denials-${os.getpid()}')
	os.mkdir(root)!
	defer { os.rmdir_all(root) or {} }
	path := root + '/resource.pressure'
	directory := open_directory(root)
	assert directory >= 0
	defer { C.close(directory) }
	device := u64(os.stat(root)!.dev)
	mut buffer := [768]u8{}
	base := 'memory_current 4096\nswap_current 1024\n'
	for invalid in ['', 'swap_max_events -1\n', 'swap_max_events  1\n', 'swap_max_events 1 extra\n',
		'swap_max_events 1\nswap_max_events 2\n', 'swap_max_events 18446744073709551616\n']! {
		os.write_file(path, base + invalid)!
		snapshot := pressure_snapshot(directory, device, &buffer[0])?
		assert snapshot.memory_bytes? == 4096 && snapshot.swap_limit_events == none
	}
	os.write_file(path, base + 'swap_max_events 1')!
	assert pressure_snapshot(directory, device, &buffer[0]) == none
	os.write_file(path, base + 'swap_max_events 0\n')!
	assert pressure_snapshot(directory, device, &buffer[0])?.swap_limit_events? == 0
	os.write_file(path, base + 'swap_max_events 18446744073709551615\n')!
	assert pressure_snapshot(directory, device, &buffer[0])?.swap_limit_events? == max_u64
	assert pressure_snapshot(directory, device + 1, &buffer[0]) == none
	os.rename(path, path + '.moved')!
	os.symlink(path + '.moved', path)!
	assert pressure_snapshot(directory, device, &buffer[0]) == none
}

fn test_memory_oom_events_distinguish_zero_from_an_unavailable_field() {
	events := parse_memory_oom_events('low 0\nhigh 0\nmax 1\noom 0\noom_kill 2\noom_group_kill 0\n')
	assert events.events? == 0 && events.kill_targets? == 2
	for invalid in ['', 'oom -1\n', 'oom  1\n', 'oom 1\noom 2\n', 'oom 1 extra\n',
		'oom 18446744073709551616\n']! {
		part := parse_memory_oom_events(invalid + 'oom_kill 18446744073709551615\n')
		assert part.events == none && part.kill_targets? == max_u64
	}
	for invalid in ['', 'oom_kill \n', 'oom_kill 0\noom_kill 1\n', 'oom_kill 1\r\n',
		'oom_kill 18446744073709551616\n', 'oom_group_kill 4\n']! {
		part := parse_memory_oom_events('oom 2\n' + invalid)
		assert part.events? == 2 && part.kill_targets == none
	}
	assert parse_memory_oom_events('oom 0\noom_kill 0') == MemoryOomEvents{}
}

fn test_memory_oom_events_require_a_verified_complete_control() ! {
	root := os.join_path(os.temp_dir(), 'vinix-group-oom-${os.getpid()}')
	os.mkdir(root)!
	defer { os.rmdir_all(root) or {} }
	path := root + '/memory.events'
	device := u64(os.stat(root)!.dev)
	directory := open_directory(root)
	assert directory >= 0
	defer { C.close(directory) }
	mut buffer := [256]u8{}
	assert memory_oom_events(directory, device, &buffer[0]) == MemoryOomEvents{}
	os.write_file(path, 'oom 0\noom_kill 0\n')!
	zero := memory_oom_events(directory, device, &buffer[0])
	assert zero.events? == 0 && zero.kill_targets? == 0
	assert memory_oom_events(directory, device + 1, &buffer[0]) == MemoryOomEvents{}
	os.rename(path, path + '.moved')!
	os.symlink(path + '.moved', path)!
	assert memory_oom_events(directory, device, &buffer[0]) == MemoryOomEvents{}
	os.rm(path)!
	os.write_file(path, 'oom 5\noom_kill 4\n' + 'x'.repeat(buffer.len))!
	assert memory_oom_events(directory, device, &buffer[0]) == MemoryOomEvents{}
}

fn test_memory_oom_policy_requires_an_exact_verified_boolean_line() ! {
	root := os.join_path(os.temp_dir(), 'vinix-group-oom-policy-${os.getpid()}')
	os.mkdir(root)!
	defer { os.rmdir_all(root) or {} }
	path := root + '/memory.oom.group'
	device := u64(os.stat(root)!.dev)
	directory := open_directory(root)
	assert directory >= 0
	defer { C.close(directory) }
	mut buffer := [3]u8{}
	assert memory_oom_policy(directory, device, &buffer[0]) == none
	os.write_file(path, '0\n')!
	assert memory_oom_policy(directory, device, &buffer[0])? == .largest_process
	os.write_file(path, '1\n')!
	assert memory_oom_policy(directory, device, &buffer[0])? == .whole_group
	assert memory_oom_policy(directory, device + 1, &buffer[0]) == none
	for invalid in ['', '1', '2\n', '0 ', ' 0\n', '01\n', '+0\n', '1\r\n', '1\n0\n']! {
		os.write_file(path, invalid)!
		assert memory_oom_policy(directory, device, &buffer[0]) == none
	}
	os.write_file(path, '1\n')!
	os.rename(path, path + '.moved')!
	os.symlink(path + '.moved', path)!
	assert memory_oom_policy(directory, device, &buffer[0]) == none
}
