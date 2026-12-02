// SPDX-License-Identifier: GPL-2.0-or-later
module main

import os
import ui2

#include "@VMODROOT/heap_tracker.h"

fn C.vinix_heap_begin()
fn C.vinix_heap_end() u64
fn C.vinix_heap_count() u32
fn C.vinix_heap_size_at(index u32) u64

fn test_activity_browsing_releases_repeated_snapshot_and_frame_allocations() {
	mut app := ActivityApp{}
	mut record := ActivitySample{pid: 900001, ppid: 1, threads: 2, memory_bytes: 1_000_000,
		cpu_time_ns: 1_000_000_000, accounting_id: 1, gpu_time_ns: 500_000_000}
	for index, byte in '/bin/worker[900001]' { record.name[index] = byte }
	mut header := ActivityTable{sample_ns: 1_000_000_000, total: 1, total_memory: 256_000_000, free_memory: 128_000_000}
	app.monitor.apply_snapshot(&header, &record, 1)
	begin_frame_elements()
	warm := app.build(ui2.rect(0, 0, 900, 540))!
	free_tree(warm)
	C.vinix_heap_begin()
	for iteration in 0 .. 100 {
		app.monitor.hierarchy = iteration % 2 == 1
		header.sample_ns += 1_000_000_000
		record.cpu_time_ns += 25_000_000
		record.gpu_time_ns += 1_000_000
		app.monitor.apply_snapshot(&header, &record, 1)
		begin_frame_elements()
		tree := app.build(ui2.rect(0, 0, 900, 540))!
		free_tree(tree)
	}
	app.close_app()
	live := C.vinix_heap_end()
	if live != 0 {
		for index in u32(0) .. C.vinix_heap_count() { eprintln(C.vinix_heap_size_at(index)) }
	}
	assert live == 0, 'Activity Monitor repeated snapshots kept ${live} bytes'
}

fn test_activity_inspector_releases_cached_line_rebuilds_and_frames() {
	mut inspector := ActivityInspector{pid: 900001, pid_text: '900001'.clone(), width: 900, status_available: true,
		command_available: true, memory_available: true, files_available: true,
		command: '/bin/worker --long-command "two words"'.clone(), status: 'State: S\nUid: 0\nThreads: 2'.clone(),
		maps: '00001000-00002000 rw-p 00000000 00:00 0 [heap]'.clone(), smaps: 'Rss: 4 kB\nPrivate_Dirty: 4 kB'.clone(),
		files: '0: /dev/tty\n1: socket:[123]'.clone()}
	inspector.tab = .diagnostics
	inspector.cgroup = '/session/desktop'.clone()
	for index in 1 .. 5 {
		inspector.diagnostics.apply(&ActivityRow{memory_bytes: 4000}, u64(index * 1000),
			ActivityInspectorIoSnapshot{}, u64(index), u64(index))
	}
	begin_frame_elements()
	warm := inspector.build(900, 540)
	free_tree(warm)
	C.vinix_heap_begin()
	for _ in 0 .. 100 {
		inspector.rebuild_lines()
		begin_frame_elements()
		tree := inspector.build(900, 540)
		free_tree(tree)
	}
	inspector.close()
	live := C.vinix_heap_end()
	if live != 0 {
		for index in u32(0) .. C.vinix_heap_count() { eprintln(C.vinix_heap_size_at(index)) }
	}
	assert live == 0, 'Inspector repeated line rebuilding kept ${live} bytes'
}

fn test_activity_short_process_view_with_all_columns_keeps_pool_buffer_owned() {
	mut app := ActivityApp{}
	defer { app.close_app() }
	mut records := [32]ActivitySample{}
	for index in 0 .. records.len {
		records[index].pid = 900001 + index
		records[index].ppid = 1
		records[index].threads = 2
		records[index].memory_bytes = 1_000_000
		for offset, byte in '/bin/worker' { records[index].name[offset] = byte }
	}
	header := ActivityTable{sample_ns: 1_000_000_000, total: u32(records.len),
		total_memory: 256_000_000, free_memory: 128_000_000}
	app.monitor.apply_snapshot(&header, &records[0], records.len)
	for columns in [activity_default_columns, activity_all_columns]! {
		app.monitor.columns = columns
		begin_frame_elements()
		free_tree(app.build(ui2.rect(0, 0, 900, 400))!)
		C.vinix_heap_begin()
		for _ in 0 .. 12 {
			begin_frame_elements()
			free_tree(app.build(ui2.rect(0, 0, 900, 400))!)
		}
		live := C.vinix_heap_end()
		assert live == 0, 'short process view with columns ${columns} retained ${live} bytes'
	}
}

fn test_activity_group_sampling_and_scrolled_frames_release_their_buffers() ! {
	scratch := os.getenv_opt('TMPDIR') or { os.temp_dir() }
	proc_root := os.join_path(scratch, 'vinix-activity-groups-${os.getpid()}')
	defer { os.rmdir_all(proc_root) or {} }
	hierarchy := proc_root + '/hierarchy'
	os.mkdir_all(proc_root + '/self')!
	os.write_file(proc_root + '/self/mountinfo', '11 1 0:4 / ${hierarchy} rw - cgroup2 cgroup2 rw\n')!
	mut monitor := ActivityMonitor{ process_total: 13 }
	defer { monitor.free_rows() }
	for pid in 20 .. 32 {
		path := os.join_path(proc_root, pid.str())
		os.mkdir_all(path)!
		os.write_file(path + '/status', 'VinixAccountingId:\t${pid}\n')!
		os.write_file(path + '/cgroup', '0::/services/${pid}\n')!
		counts_dir := '${hierarchy}/services/${pid}'
		os.mkdir_all(counts_dir)!
		count_file := counts_dir + '/' + activity_group_count_file
		os.write_file(count_file, 'direct 2\nsubtree 4\n')!
		os.write_file(counts_dir + '/cgroup.freeze', if pid % 2 == 0 { '1\n' } else { '0\n' })!
		throttle := if pid % 2 == 0 { 1_750_000 } else { 7 }
		os.write_file(counts_dir + '/cpu.stat', 'usage_usec 3250000\nuser_usec 3249993\nsystem_usec 7\nnr_periods 29\nthrottled_usec ${throttle}\n')!
		os.write_file(counts_dir + '/cpu.max', if pid % 2 == 0 { '25000 100000\n' } else { 'max 75000\n' })!
		os.write_file(counts_dir + '/resource.pressure', 'level normal\nmemory_current 4194304\nmemory_max 16777216\nmemory_high 8388608\nmemory_max_events 0\nmemory_high_events 5\ncpu_throttled_events 20\nio_throttled_events 2\nmemory_peak 6291456\nswap_max_events 11\n')!
		os.write_file(counts_dir + '/memory.events', 'oom 2\noom_kill 4\n')!
		os.write_file(counts_dir + '/memory.oom.group', if pid % 2 == 0 { '0\n' } else { '1\n' })!
		os.write_file(counts_dir + '/memory.swap.current', '524288\n')!
		os.write_file(counts_dir + '/memory.swap.max', if pid % 2 == 0 { '1048576\n' } else { 'max\n' })!
		os.write_file(counts_dir + '/io.stat', '8:0 rbytes=4096 wbytes=0 rios=1 wios=0\n8:16 rbytes=0 wbytes=16384 rios=0 wios=4\n')!
		os.write_file(counts_dir + '/io.max', if pid % 2 == 0 { '8:0 rbps=max wbps=max riops=1 wiops=max\n' } else { '' })!
		os.write_file(counts_dir + '/pids.current', '17\n')!
		os.write_file(counts_dir + '/pids.max', if pid % 2 == 0 { '64\n' } else { 'max\n' })!
		os.write_file(counts_dir + '/pids.peak', '21\n')!
		os.write_file(counts_dir + '/pids.events', 'max 3\n')!
		os.write_file(counts_dir + '/cgroup.stat', 'nr_descendants ${pid % 2}\nnr_dying_descendants 0\n')!
		os.write_file(counts_dir + '/cgroup.max.descendants', if pid % 2 == 0 { '7\n' } else { 'max\n' })!
		os.write_file(counts_dir + '/cgroup.max.depth', '0\n')!
		info := os.stat(count_file)!
		os.write_file(path + '/cgroup_identity', '${pid} ${info.dev} ${info.inode}\n0::/services/${pid}\n')!
		monitor.rows << ActivityRow{ pid: pid, pid_text: pid.str(), accounting_id: u64(pid) }
	}
	mut groups := ActivityGroups{}
	groups.sample(unsafe { &monitor }, proc_root)
	assert groups.rows[0].count_text == '2 / 4'
	assert groups.rows[0].descendants_text == '0' && groups.rows[1].descendants_text == '1'
	assert groups.rows[0].descendant_limit_text == '7' && groups.rows[0].depth_limit_text == '0'
	assert groups.rows[1].live?.topology.max_descendants == ?u64(max_u64)
	assert groups.rows[0].local_freeze_label() == tr('activity.groups.freeze_on')
	assert groups.rows[1].local_freeze_label() == tr('activity.groups.freeze_off')
	assert groups.rows[0].cpu_text == '3.25 s'
	assert groups.rows[0].cpu_user_text == '3.24 s' && groups.rows[0].cpu_system_text == '7 µs'
	assert groups.rows[0].live?.memory_bytes? == 4194304
	assert groups.rows[0].memory_peak_text == human_size(6291456)
	assert groups.rows[0].live?.disk_io?.read_bytes == 4096
	assert groups.rows[0].live?.disk_io?.write_bytes == 16384
	assert groups.rows[0].disk_read_ops_text == '1' && groups.rows[0].disk_write_ops_text == '4'
	assert groups.rows[0].disk_limit_devices_text == '1' && groups.rows[1].disk_limit_devices_text == '0'
	assert groups.rows[0].disk_limit_types_label() == tr('activity.groups.disk_limit_operation_rate')
	assert groups.rows[1].disk_limit_types_label() == tr('activity.groups.disk_limit_none')
	assert groups.rows[0].pressure_text() == tr('activity.resources.pressure.normal')
	assert groups.rows[0].memory_high_text == human_size(8388608)
	assert groups.rows[0].memory_limit_text == human_size(16777216)
	assert groups.rows[0].memory_high_events_text == '5' && groups.rows[0].memory_limit_events_text == '0'
	assert groups.rows[0].memory_oom_events_text == '2' && groups.rows[0].memory_oom_targets_text == '4'
	assert groups.rows[0].memory_oom_policy_label() == tr('activity.groups.memory_oom_largest_process')
	assert groups.rows[1].memory_oom_policy_label() == tr('activity.groups.memory_oom_whole_group')
	assert groups.rows[0].swap_text == human_size(524288)
	assert groups.rows[0].swap_limit_text == human_size(1048576)
	assert groups.rows[0].swap_limit_events_text == '11'
	assert groups.rows[0].cpu_throttles_text == '20' && groups.rows[0].io_throttles_text == '2'
	assert groups.rows[0].cpu_throttle_time_text == '1.75 s' && groups.rows[1].cpu_throttle_time_text == '7 µs'
	assert groups.rows[0].cpu_periods_elapsed_text == '29' && groups.rows[1].cpu_periods_elapsed_text == '29'
	assert groups.rows[0].tasks_text == '17' && groups.rows[0].task_limit_label() == '64'
	assert groups.rows[0].task_peak_text == '21' && groups.rows[0].task_denials_text == '3'
	assert groups.rows[1].task_limit_label() == tr('activity.groups.unlimited')
	begin_frame_elements()
	free_tree(groups.build(440, groups.content_height(), 150, 320))
	C.vinix_heap_begin()
	for _ in 0 .. 24 {
		groups.sample(unsafe { &monitor }, proc_root)
		begin_frame_elements()
		free_tree(groups.build(440, groups.content_height(), 150, 320))
	}
	groups.free()
	live := C.vinix_heap_end()
	if live != 0 {
		for index in u32(0) .. C.vinix_heap_count() { eprintln(C.vinix_heap_size_at(index)) }
	}
	assert live == 0, 'Activity Groups sampling and drawing retained ${live} bytes'
}

fn test_activity_energy_releases_package_power_labels() {
	mut energy := ActivityEnergy{ package_mw: i64(11925) }
	begin_frame_elements()
	free_tree(energy.build(480, activity_energy_min_height))
	C.vinix_heap_begin()
	for index in 0 .. 24 {
		energy.package_mw = none
		if index % 2 == 0 { energy.package_mw = i64(11925) }
		begin_frame_elements()
		free_tree(energy.build(480, activity_energy_min_height))
	}
	assert C.vinix_heap_end() == 0
}
