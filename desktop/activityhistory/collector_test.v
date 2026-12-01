// SPDX-License-Identifier: GPL-2.0-or-later
module activityhistory

import os

$if track_heap ? {
	#include "@VMODROOT/tools/tests/heap_tracker.h"
	fn C.vinix_heap_begin()
	fn C.vinix_heap_end() u64
}

fn fixture_counters(proc_root string, busy int, idle int, io int) ! {
	os.write_file(proc_root + '/stat', 'cpu ${busy} 0 0 ${idle}\n')!
	os.write_file(proc_root + '/meminfo', 'MemTotal: 1000 kB\nMemAvailable: 670 kB\n')!
	os.write_file(proc_root + '/activity_io', 'disk_read_bytes: ${io}\ndisk_write_bytes: ${io * 2}\nnet_recv_bytes: ${io * 3}\nnet_send_bytes: ${io * 4}\n')!
}

fn test_collector_opt_in_sampling_writer_handoff_and_disable() ! {
	home := '${os.temp_dir()}/vinix-activity-collector-${os.getpid()}'
	proc_root := home + '/proc'
	os.mkdir(home, mode: 0o700)!
	defer { os.rmdir_all(home) or {} }
	os.mkdir(proc_root)!
	fixture_counters(proc_root, 100, 100, 0)!
	mut collector := Collector{}
	collector.tick_at(home, proc_root, 10_000, 1_000_000)
	assert !os.exists(home + '/' + directory_name)
	assert !collector.due(24_999)
	home_fd := open_home(home)
	assert home_fd >= 0
	defer { C.close(home_fd) }
	mut app := Archive{}
	defer { app.close() }
	assert app.acquire(home_fd, true) == .locked
	assert app.publish(magic.bytes(), false)
	mut competing := Archive{}
	assert competing.acquire(home_fd, false) == .busy
	archive_path := home + '/' + directory_name + '/' + file_name
	collector.tick_at(home, proc_root, 25_000, 1_015_000)
	assert os.read_file(archive_path)! == magic
	app.close()
	collector.tick_at(home, proc_root, 40_000, 1_030_000)
	assert app.acquire(home_fd, false) == .locked
	first, first_state := app.read()
	assert first_state == .loaded
	assert first.count == 1
	assert first.points[0].valid == 2 && first.points[0].values[1] == 3300
	app.close()
	fixture_counters(proc_root, 160, 120, 15_000)!
	collector.tick_at(home, proc_root, 55_000, 1_045_000)
	assert app.acquire(home_fd, false) == .locked
	second, second_state := app.read()
	assert second_state == .loaded
	assert second.count == 2
	assert second.points[1].valid == 63
	assert second.points[1].values == [u64(7500), 3300, 1000, 2000, 3000, 4000]!
	fixture_counters(proc_root, 210, 150, 21_000)!
	collector.tick_at(home, proc_root, 70_000, 1_060_000)
	occupied, _ := app.read()
	assert occupied.count == 2
	app.close()
	collector.tick_at(home, proc_root, 85_000, 1_075_000)
	assert app.acquire(home_fd, false) == .locked
	returned, returned_state := app.read()
	assert returned_state == .loaded
	assert returned.count == 4
	assert returned.points[2].wall_ms == 1_074_999 && returned.points[2].valid == 0
	assert returned.points[3].valid == 2
	assert app.disable()
	app.close()
	collector.tick_at(home, proc_root, 100_000, 1_090_000)
	assert !os.exists(archive_path)
}

fn test_collector_keeps_valid_wall_times_when_clock_moves_back() ! {
	home := '${os.temp_dir()}/vinix-activity-clock-${os.getpid()}'
	os.mkdir(home, mode: 0o700)!
	defer { os.rmdir_all(home) or {} }
	fixture_counters(home, 100, 100, 0)!
	home_fd := open_home(home)
	defer { C.close(home_fd) }
	mut app := Archive{}
	defer { app.close() }
	assert app.acquire(home_fd, true) == .locked
	mut initial := Record{}
	initial.append(Sample{ wall_ms: 999, valid: 2, values: [u64(0), 3200, 0, 0, 0, 0]! })
	initial.append(Sample{ wall_ms: 20_000 })
	assert app.publish(initial.encode(), false)
	app.close()
	mut collector := Collector{}
	collector.tick_at(home, home, 25_000, 1000)
	assert app.acquire(home_fd, false) == .locked
	record, state := app.read()
	assert state == .loaded && record.count == 2
	assert record.points[0].wall_ms == 999 && record.points[1].wall_ms == 1000
}

fn test_repeated_checkpoints_expire_samples_and_release_temporary_allocations() ! {
	$if track_heap ? {
		home := '${os.temp_dir()}/vinix-activity-memory-${os.getpid()}'
		os.mkdir(home, mode: 0o700)!
		defer { os.rmdir_all(home) or {} }
		fixture_counters(home, 100, 100, 0)!
		home_fd := open_home(home)
		defer { C.close(home_fd) }
		mut app := Archive{}
		defer { app.close() }
		assert app.acquire(home_fd, true) == .locked
		assert app.publish(magic.bytes(), false)
		app.close()
		mut collector := Collector{}
		collector.tick_at(home, home, 1000, 1_000_000)
		C.vinix_heap_begin()
		for i in 1 .. 65 {
			collector.tick_at(home, home, 1000 + u64(i) * checkpoint_ms, 1_000_000 + u64(i) * checkpoint_ms)
		}
		assert C.vinix_heap_end() == 0
		assert app.acquire(home_fd, false) == .locked
		record, state := app.read()
		assert state == .loaded && record.count == 21
		assert record.points[20].wall_ms == 1_960_000
	}
}
