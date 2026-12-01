// SPDX-License-Identifier: GPL-2.0-or-later
module main

import desktop.activityhistory
import os
import ui2

fn activity_history_test_sample(cpu u64) ActivityHistorySample {
	return ActivityHistorySample{
		valid:  0b110111
		values: [cpu, u64(5201), 4096, 0, 10, 20]!
	}
}

fn test_activity_resource_history_restores_bounded_aggregate_samples_without_baselines() {
	mut charts := ActivityResources{}
	for i in 1 .. 66 {
		charts.append_history_sample(activity_history_test_sample(u64(i * 100)), u64(i * 1000))
	}
	data := charts.encode_history(65_000, 1_000_000)
	defer { unsafe { data.free() } }
	assert data.len == activity_history_limit
	record := activity_history_decode(data) or { panic('cannot decode history') }
	assert record.count == 60 && record.points[0].values[0] == 600
	mut reopened := ActivityResources{}
	reopened.restore_history(&record, 80_000, 1_010_000)
	assert reopened.cpu_history.count == 60
	assert reopened.cpu_history.values[reopened.cpu_history.index(0)] == 7
	assert reopened.memory_history.values[reopened.memory_history.index(0)] == 52.01
	assert reopened.net_send_history.values[reopened.net_send_history.index(0)] == 20
	assert !reopened.disk_write_history.valid[reopened.disk_write_history.index(0)]
	assert reopened.cpu_history.times[reopened.cpu_history.index(58)] == 70_000
	assert !reopened.memory_history.available()
	assert !reopened.previous_cpu.all.valid && !reopened.io_initialized && reopened.last_ms == 0
	assert reopened.core_history[0].count == 0
	mut expired := ActivityResources{}
	expired.restore_history(&record, 500_000, 1_300_001)
	assert expired.cpu_history.count == 0
}

fn test_activity_resource_history_rejects_unknown_corrupted_and_excess_records() {
	mut charts := ActivityResources{}
	charts.append_history_sample(activity_history_test_sample(1000), 10)
	charts.append_history_sample(activity_history_test_sample(2000), 20)
	data := charts.encode_history(20, 50_000)
	defer { unsafe { data.free() } }
	for offset in [0, activity_history_magic.len + 8, activity_history_magic.len + 10] {
		mut invalid := data.clone()
		invalid[offset] = 255
		assert activity_history_decode(invalid) == none
		unsafe { invalid.free() }
	}
	mut duplicate := data.clone()
	for i in 0 .. 8 {
		duplicate[activity_history_magic.len + activity_history_record_size + i] = data[activity_history_magic.len + i]
	}
	assert activity_history_decode(duplicate) == none
	unsafe { duplicate.free() }
	assert activity_history_decode(data[..data.len - 1]) == none
}

fn test_activity_resource_history_is_opt_in_and_can_be_cleared_and_disabled() ! {
	home := activity_preferences_test_home('resource-history')
	directory := '${home}/${activity_history_directory}'
	path := '${directory}/${activity_history_file}'
	defer {
		os.rmdir_all(home) or {}
		unsafe {
			path.free()
			directory.free()
			home.free()
		}
	}
	mut app := ActivityApp{ view: .resources }
	app.load_view_preferences(home)
	app.view = .resources
	app.resources.load_history(app.preferences.home_fd, 80_000, 1_000_000)
	assert !app.resources.storage.enabled && !os.exists(directory)
	app.resources.append_history_sample(activity_history_test_sample(1501), 80_000)
	app.resources.toggle_history(app.preferences.home_fd, 81_000, 1_000_000)
	assert app.resources.storage.enabled && !app.resources.storage.failed
	assert os.lstat(directory)!.mode & 0o777 == 0o700
	assert os.lstat(path)!.mode & 0o777 == 0o600
	start := os.read_bytes(path)!
	defer { unsafe { start.free() } }
	mut lease := activityhistory.Archive{}
	defer { lease.close() }
	assert lease.acquire(app.preferences.home_fd, false) == .busy
	mut competing := &ActivityResources{ storage: ActivityHistoryStorage{ archive: activityhistory.Archive{} } }
	defer {
		competing.storage.close()
		unsafe { free(competing) }
	}
	competing.load_history(app.preferences.home_fd, 82_000, 1_001_000)
	assert !competing.storage.enabled && competing.storage.failed
	assert competing.storage.retry_at == 83_000
	competing.toggle_history(app.preferences.home_fd, 82_000, 1_001_000)
	during := os.read_bytes(path)!
	assert during == start
	unsafe { during.free() }
	competing.append_history_sample(activity_history_test_sample(9999), 82_000)
	app.close_app()
	mut reopened := ActivityApp{}
	reopened.load_view_preferences(home)
	defer { reopened.close_app() }
	competing.load_history(reopened.preferences.home_fd, 83_000, 1_002_000)
	assert competing.storage.enabled && !competing.storage.failed && competing.storage.retry_at == 0
	assert competing.cpu_history.count == 2
	assert competing.cpu_history.values[competing.cpu_history.index(0)] == 15.01
	competing.storage.close()
	reopened.view = .resources
	reopened.resources.load_history(reopened.preferences.home_fd, 82_000, 1_001_000)
	assert reopened.resources.storage.enabled && reopened.resources.cpu_history.count == 2
	assert reopened.resources.cpu_history.values[reopened.resources.cpu_history.index(0)] == 15.01
	reopened.resources.sample(&ActivityMonitor{ sampled_ns: 82_000 * u64(1_000_000) })
	assert reopened.resources.cpu_history.count == 3
	begin_frame_elements()
	tree := reopened.build(ui2.rect(0, 0, 800, 520))!
	assert activity_preferences_test_find(tree, activity_action_keep_history) != none
	free_tree(tree)
	reopened.handle(activity_action_clear_history)!
	assert reopened.resources.cpu_history.count == 0 && reopened.resources.storage.enabled
	assert os.file_size(path) == u64(activity_history_magic.len)
	reopened.handle(activity_action_keep_history)!
	assert !reopened.resources.storage.enabled && !os.exists(path)
}

fn test_activity_resource_history_refuses_foreign_paths_and_permission_changes() ! {
	home := activity_preferences_test_home('resource-history-unsafe')
	directory := '${home}/${activity_history_directory}'
	path := '${directory}/${activity_history_file}'
	outside := '${home}/outside'
	defer {
		os.rmdir_all(home) or {}
		unsafe {
			path.free()
			outside.free()
			directory.free()
			home.free()
		}
	}
	os.mkdir(directory)!
	os.chmod(directory, 0o700)!
	os.write_file(outside, activity_history_magic)!
	os.chmod(outside, 0o600)!
	os.symlink(outside, path)!
	mut app := ActivityApp{}
	app.load_view_preferences(home)
	defer { app.close_app() }
	app.resources.load_history(app.preferences.home_fd, 100, 100)
	assert !app.resources.storage.enabled && app.resources.storage.failed
	app.resources.toggle_history(app.preferences.home_fd, 100, 100)
	assert !app.resources.storage.enabled && os.is_link(path)
	os.rm(path)!
	os.write_file(path, activity_history_magic)!
	os.chmod(path, 0o644)!
	app.resources.load_history(app.preferences.home_fd, 100, 100)
	assert !app.resources.storage.enabled && app.resources.storage.failed
	assert os.read_file(outside)! == activity_history_magic
}
