// SPDX-License-Identifier: GPL-2.0-or-later
module main

import desktop.activitygroupio
import os
import ui2

fn activity_groups_test_process(proc_root string, pid string, accounting_id string, membership string) ! {
	path := '${proc_root}/${pid}'
	os.mkdir_all(path)!
	os.write_file(path + '/status', 'Pid:\t${pid}\nVinixAccountingId:\t${accounting_id}\n')!
	os.write_file(path + '/cgroup', membership)!
}

fn test_activity_groups_match_full_path_and_sample_identity() ! {
	scratch := os.getenv_opt('TMPDIR') or { os.temp_dir() }
	proc_root := os.join_path(scratch, 'vinix-activity-groups-fixture-${os.getpid()}')
	os.mkdir(proc_root)!
	defer { os.rmdir_all(proc_root) or {} }
	activity_groups_test_process(proc_root, '20', '4', '0::/team-a/worker\n')!
	activity_groups_test_process(proc_root, '21', '5', '0::/team-a/worker\n')!
	activity_groups_test_process(proc_root, '22', '6', '0::/team-b/worker\n')!
	activity_groups_test_process(proc_root, '23', '7', '0::/unsafe\tname\n')!
	activity_groups_test_process(proc_root, '24', '90', '0::/private/new-owner\n')!
	activity_groups_test_process(proc_root, '25', '9', '0::/\n')!
	mut app := ActivityApp{ view: .groups }
	defer { app.close_app() }
	app.monitor.process_total = 9
	app.monitor.rows = [
		ActivityRow{
			pid:           20
			pid_text:      '20'
			accounting_id: 4
			cpu_time_ns:   4_000_000_000
			gpu_time_ns:   500_000_000
			memory_bytes:  8200
		},
		ActivityRow{
			pid:           21
			pid_text:      '21'
			accounting_id: 5
			cpu_time_ns:   2_000_000_000
			gpu_time_ns:   700_000_000
			memory_bytes:  300
		},
		ActivityRow{ pid: 22, pid_text: '22', accounting_id: 6, memory_bytes: 4096 },
		ActivityRow{ pid: 23, pid_text: '23', accounting_id: 7, memory_bytes: 4096 },
		ActivityRow{ pid: 24, pid_text: '24', accounting_id: 8, memory_bytes: 4096 },
		ActivityRow{ pid: 25, pid_text: '25', accounting_id: 9, gpu_time_ns: 0 },
		ActivityRow{ pid: 26, pid_text: '26', accounting_id: 0 },
	]
	app.groups.sample(&app.monitor, proc_root)
	assert app.groups.rows.len == 3
	assert app.groups.skipped == 5
	assert app.groups.rows[0].path == '/' && app.groups.rows[0].gpu_text == '0.00 s'
	a := &app.groups.rows[1]
	assert a.path == '/team-a/worker' && a.count == 2
	assert a.cpu_ns? == 6_000_000_000 && a.gpu_ns? == 1_200_000_000 && a.rss_bytes? == 8500
	b := &app.groups.rows[2]
	assert b.path == '/team-b/worker' && b.count == 1
	assert b.descendants_text == '—'
	assert b.descendant_limit_text == '—' && b.depth_limit_text == '—'
	assert b.local_freeze_label() == '—'
	assert b.gpu_ns == none && b.gpu_text == '—'
	assert b.disk_read_text == '—' && b.disk_write_text == '—'
	assert b.disk_read_ops_text == '—' && b.disk_write_ops_text == '—'
	assert b.disk_limit_devices_text == '—'
	assert b.disk_limit_types_label() == '—'
	assert b.pressure_text() == '—' && b.cpu_throttles_text == '—' && b.io_throttles_text == '—'
	assert b.cpu_user_text == '—' && b.cpu_system_text == '—'
	assert b.cpu_throttle_time_text == '—'
	assert b.cpu_periods_elapsed_text == '—'
	assert b.cpu_quota_label() == '—' && b.cpu_period_text == '—'
	assert b.memory_peak_text == '—'
	assert b.memory_high_text == '—' && b.memory_limit_text == '—'
	assert b.memory_high_events_text == '—' && b.memory_limit_events_text == '—'
	assert b.memory_oom_events_text == '—' && b.memory_oom_targets_text == '—'
	assert b.memory_oom_policy_label() == '—'
	assert b.swap_text == '—' && b.swap_limit_text == '—'
	assert b.swap_limit_events_text == '—'
	assert b.tasks_text == '—' && b.task_limit_label() == '—'
	assert b.task_peak_text == '—' && b.task_denials_text == '—'
	begin_frame_elements()
	tree := app.build(ui2.rect(0, 0, 900, activity_group_height + 160))!
	assert activity_views_element(tree, 'activity.view.groups') != none
	body := activity_views_element(tree, 'activity.groups') or { panic('missing group summary') }
	assert body.children.any(it.text == '/team-a/worker')
	assert body.children.any(it.text == '6.00 s')
	free_tree(tree)
	app.handle('activity.view.processes')!
	assert app.groups.rows.len == 0
}

fn test_activity_group_unknown_and_overflow_do_not_become_known_totals() ! {
	assert activity_group_sum(u64(max_u64), 1) == none
	assert activity_group_sum(none, 0) == none
	assert activity_group_sum(u64(5), 0)? == 5
}

fn test_activity_groups_only_use_counters_from_the_bound_directory() ! {
	workspace := os.join_path(os.temp_dir(), 'vinix-activity-group-counts-${os.getpid()}')
	defer { os.rmdir_all(workspace) or {} }
	proc_root := workspace + '/proc'
	self := proc_root + '/self'
	misleading := workspace + '/wrong'
	hierarchy := workspace + '/hierarchy'
	os.mkdir_all(self)!
	os.mkdir_all(misleading + '/batch')!
	os.mkdir_all(hierarchy + '/batch')!
	os.write_file(self + '/mountinfo', '11 1 0:4 / ${misleading} rw - cgroup2 cgroup2 rw\n12 1 0:4 / ${hierarchy} rw - cgroup2 cgroup2 rw\n')!
	activity_groups_test_process(proc_root, '22', '6', '0::/batch\n')!
	count_file := hierarchy + '/batch/' + activity_group_count_file
	topology_file := hierarchy + '/batch/cgroup.stat'
	descendant_limit_file := hierarchy + '/batch/cgroup.max.descendants'
	depth_limit_file := hierarchy + '/batch/cgroup.max.depth'
	freeze_file := hierarchy + '/batch/cgroup.freeze'
	cpu_file := hierarchy + '/batch/cpu.stat'
	cpu_limit_file := hierarchy + '/batch/cpu.max'
	memory_file := hierarchy + '/batch/resource.pressure'
	oom_file := hierarchy + '/batch/memory.events'
	policy_file := hierarchy + '/batch/memory.oom.group'
	swap_file := hierarchy + '/batch/memory.swap.current'
	swap_limit_file := hierarchy + '/batch/memory.swap.max'
	disk_file := hierarchy + '/batch/io.stat'
	disk_limit_file := hierarchy + '/batch/io.max'
	tasks_file := hierarchy + '/batch/pids.current'
	limit_file := hierarchy + '/batch/pids.max'
	peak_file := hierarchy + '/batch/pids.peak'
	denials_file := hierarchy + '/batch/pids.events'
	os.write_file(count_file, 'direct 12\nsubtree 16\n')!
	os.write_file(topology_file, 'nr_descendants 6\nnr_dying_descendants 9\n')!
	os.write_file(descendant_limit_file, '17\n')!
	os.write_file(depth_limit_file, '3\n')!
	os.write_file(freeze_file, '0\n')!
	os.write_file(cpu_file, 'usage_usec 9250000\nuser_usec 9000000\nsystem_usec 250000\nnr_periods 29\nthrottled_usec 1750000\n')!
	os.write_file(cpu_limit_file, '25000 100000\n')!
	pressure_snapshot := 'level warning\ngeneration 4\nmemory_current 4194304\nmemory_max 18446744073709551615\nmemory_high 2097152\nmemory_max_events 0\nmemory_high_events 7\ncpu_throttled_events 42\nio_throttled_events 0\nmemory_peak 6291456\nswap_max_events 27\n'
	os.write_file(memory_file, pressure_snapshot)!
	os.write_file(oom_file, 'low 0\nhigh 7\nmax 0\noom 0\noom_kill 3\noom_group_kill 0\n')!
	os.write_file(policy_file, '0\n')!
	os.write_file(swap_file, '524288\n')!
	os.write_file(swap_limit_file, '1048576\n')!
	os.write_file(disk_file, '8:0 rbytes=0 wbytes=2048 rios=0 wios=1\n8:16 rbytes=4096 wbytes=6144 rios=1 wios=1\n')!
	disk_limits := '8:0 rbps=max wbps=4096 riops=max wiops=7\n8:16 rbps=20 wbps=max riops=max wiops=max\n'
	os.write_file(disk_limit_file, disk_limits)!
	os.write_file(tasks_file, '87\n')!
	os.write_file(limit_file, '64\n')!
	os.write_file(peak_file, '101\n')!
	os.write_file(denials_file, 'max 13\n')!
	os.write_file(misleading + '/batch/' + activity_group_count_file, 'direct 88\nsubtree 99\n')!
	os.write_file(misleading + '/batch/cgroup.stat', 'nr_descendants 82\nnr_dying_descendants 0\n')!
	os.write_file(misleading + '/batch/cgroup.max.descendants', 'max\n')!
	os.write_file(misleading + '/batch/cgroup.max.depth', '0\n')!
	os.write_file(misleading + '/batch/cgroup.freeze', '1\n')!
	os.write_file(misleading + '/batch/cpu.stat', 'usage_usec 222\n')!
	os.write_file(misleading + '/batch/cpu.max', '9000 9000\n')!
	os.write_file(misleading + '/batch/resource.pressure', 'memory_current 123456\nmemory_peak 9876543\nswap_max_events 789\n')!
	os.write_file(misleading + '/batch/memory.events', 'oom 451\noom_kill 452\n')!
	os.write_file(misleading + '/batch/memory.oom.group', '1\n')!
	os.write_file(misleading + '/batch/memory.swap.current', '100\n')!
	os.write_file(misleading + '/batch/memory.swap.max', '200\n')!
	os.write_file(misleading + '/batch/io.stat', '8:0 rbytes=1048576 wbytes=0 rios=256 wios=0\n')!
	os.write_file(misleading + '/batch/io.max', '')!
	os.write_file(misleading + '/batch/pids.current', '99\n')!
	os.write_file(misleading + '/batch/pids.max', '100\n')!
	os.write_file(misleading + '/batch/pids.peak', '222\n')!
	os.write_file(misleading + '/batch/pids.events', 'max 12\n')!
	info := os.stat(count_file)!
	source := proc_root + '/22/cgroup_identity'
	os.write_file(source, '6 ${info.dev} ${info.inode}\n0::/batch\n')!
	mut app := ActivityApp{ view: .groups }
	defer { app.close_app() }
	app.monitor.rows = [ActivityRow{
		pid: 22, pid_text: '22', accounting_id: 6, cpu_time_ns: 2_500_000_000, gpu_time_ns: 0,
		memory_bytes: 8192,
	}]
	app.groups.sample(&app.monitor, proc_root)
	live := app.groups.rows[0].live?
	assert live.counts == ActivityGroupCounts{12, 16}
	assert live.descendants? == 6 && app.groups.rows[0].descendants_text == '6'
	assert live.topology.max_descendants? == 17 && live.topology.max_depth? == 3
	assert live.local_freeze == ?bool(false)
	assert app.groups.rows[0].local_freeze_label() == tr('activity.groups.freeze_off')
	assert live.cpu_ns? == 9_250_000_000
	assert live.cpu_user_ns? == 9_000_000_000 && live.cpu_system_ns? == 250_000_000
	assert live.cpu_throttled_ns? == 1_750_000_000
	assert live.cpu_periods_elapsed? == 29
	assert live.cpu_limit?.quota_us? == 25000 && live.cpu_limit?.period_us == 100000
	assert live.memory_bytes? == 4194304
	assert live.memory_peak_bytes? == 6291456
	assert live.memory.high_bytes? == 2097152 && live.memory.max_bytes? == max_u64
	assert live.memory.high_events? == 7 && live.memory.max_events? == 0
	assert live.memory_oom.events? == 0 && live.memory_oom.kill_targets? == 3
	assert live.oom_policy? == .largest_process
	assert live.swap.bytes? == 524288 && live.swap.max_bytes? == 1048576
	assert live.swap_limit_events? == 27 && app.groups.rows[0].swap_limit_events_text == '27'
	assert live.disk_io?.read_bytes == 4096 && live.disk_io?.write_bytes == 8192
	assert live.disk_io?.read_ops == 1 && live.disk_io?.write_ops == 2
	assert live.disk_limits? == activitygroupio.DiskLimits{2, true, true}
	assert live.pressure?.memory == .warning
	assert live.pressure?.cpu_throttles == 42 && live.pressure?.io_throttles == 0
	assert live.tasks.current? == 87 && live.tasks.limit? == 64
	assert live.tasks.peak? == 101 && live.tasks.denials? == 13
	assert app.groups.rows[0].count_text == '12 / 16'
	assert app.groups.rows[0].cpu_text == '9.25 s'
	assert app.groups.rows[0].cpu_user_text == '9.00 s' && app.groups.rows[0].cpu_system_text == '0.25 s'
	assert app.groups.rows[0].cpu_throttle_time_text == '1.75 s'
	assert app.groups.rows[0].cpu_periods_elapsed_text == '29'
	assert app.groups.rows[0].memory_text == human_size(4194304)
	assert app.groups.rows[0].memory_peak_text == human_size(6291456)
	assert app.groups.rows[0].disk_read_text == human_size(4096)
	assert app.groups.rows[0].disk_write_text == human_size(8192)
	assert app.groups.rows[0].disk_read_ops_text == '1' && app.groups.rows[0].disk_write_ops_text == '2'
	assert app.groups.rows[0].disk_limit_devices_text == '2'
	assert app.groups.rows[0].disk_limit_types_label() == tr('activity.groups.disk_limit_both_rates')
	begin_frame_elements()
	tree := app.build(ui2.rect(0, 0, 900, 460))!
	body := activity_views_element(tree, 'activity.groups') or { panic('missing group summary') }
	assert body.children.any(it.text == tr('activity.groups.live_count'))
	assert body.children.any(it.text == tr('activity.groups.live_cpu'))
	assert body.children.any(it.text == tr('activity.groups.cpu_user_time') && it.frame.y == f64(activity_group_top + 60))
	assert body.children.any(it.text == tr('activity.groups.cpu_system_time') && it.frame.y == f64(activity_group_top + 60))
	assert body.children.any(it.text == '9.00 s' && it.frame.y == f64(activity_group_top + 78))
	assert body.children.any(it.text == '0.25 s' && it.frame.y == f64(activity_group_top + 78))
	assert body.children.any(it.text == tr('activity.groups.live_memory'))
	assert body.children.any(it.text == tr('activity.groups.memory_peak') && it.frame.y == f64(activity_group_top + 180))
	assert body.children.any(it.text == human_size(6291456) && it.frame.y == f64(activity_group_top + 198))
	assert body.children.any(it.text == tr('activity.inspector.io.disk_write'))
	assert body.children.any(it.text == tr('activity.inspector.io.disk_read') && it.frame.y > f64(activity_group_top + 38))
	assert body.children.any(it.text == tr('activity.groups.disk_read_ops') && it.frame.y == f64(activity_group_top + 140))
	assert body.children.any(it.text == tr('activity.groups.disk_write_ops') && it.frame.y == f64(activity_group_top + 140))
	assert body.children.any(it.text == '1' && it.frame.y == f64(activity_group_top + 158))
	assert body.children.any(it.text == '2' && it.frame.y == f64(activity_group_top + 158))
	assert body.children.any(it.text == tr('activity.groups.disk_limit_devices'))
	assert body.children.any(it.text == tr('activity.groups.disk_limit_types'))
	assert body.children.any(it.text == tr('activity.groups.disk_limit_both_rates'))
	assert body.children.any(it.text == tr('activity.groups.memory_pressure'))
	assert body.children.any(it.text == tr('activity.groups.cpu_throttles'))
	assert body.children.any(it.text == tr('activity.groups.cpu_periods_elapsed') && it.frame.y == f64(activity_group_top + 260))
	assert body.children.any(it.text == '29' && it.frame.y == f64(activity_group_top + 278))
	assert body.children.any(it.text == tr('activity.groups.cpu_throttle_time'))
	assert body.children.any(it.text == '1.75 s')
	assert body.children.any(it.text == tr('activity.groups.descendants') && it.frame.y == f64(activity_group_top + 300))
	assert body.children.any(it.text == '6' && it.frame.y == f64(activity_group_top + 318))
	assert body.children.any(it.text == tr('activity.groups.cpu_quota'))
	assert body.children.any(it.text == tr('activity.groups.cpu_period'))
	assert body.children.any(it.text == '25000 µs') && body.children.any(it.text == '100000 µs')
	assert body.children.any(it.text == tr('activity.groups.io_throttles'))
	assert body.children.any(it.text == tr('activity.groups.memory_high'))
	assert body.children.any(it.text == tr('activity.groups.memory_limit'))
	assert body.children.any(it.text == tr('activity.groups.memory_high_events'))
	assert body.children.any(it.text == tr('activity.groups.memory_limit_events'))
	assert body.children.any(it.text == tr('activity.groups.memory_oom_events'))
	assert body.children.any(it.text == tr('activity.groups.memory_oom_targets'))
	assert body.children.any(it.text == tr('activity.groups.memory_oom_policy'))
	assert body.children.any(it.text == tr('activity.groups.memory_oom_largest_process'))
	assert body.children.any(it.text == tr('activity.groups.swap'))
	assert body.children.any(it.text == tr('activity.groups.swap_limit'))
	assert body.children.any(it.text == tr('activity.groups.swap_limit_events')
		&& it.frame.y == f64(activity_group_top + 540))
	assert body.children.any(it.text == '27' && it.frame.y == f64(activity_group_top + 558))
	assert body.children.any(it.text == human_size(524288))
	assert body.children.any(it.text == human_size(1048576))
	assert body.children.any(it.text == human_size(2097152)) && body.children.any(it.text == '7')
	assert body.children.any(it.text == tr('activity.groups.unlimited'))
	assert body.children.any(it.text == tr('activity.groups.tasks'))
	assert body.children.any(it.text == tr('activity.groups.task_limit'))
	assert body.children.any(it.text == tr('activity.groups.task_peak'))
	assert body.children.any(it.text == tr('activity.groups.task_denials'))
	assert body.children.any(it.text == '87') && body.children.any(it.text == '64')
	assert body.children.any(it.text == '101') && body.children.any(it.text == '13')
	assert body.children.any(it.text == tr('activity.resources.pressure.high'))
	assert body.children.any(it.text == '42') && body.children.any(it.text == '0')
	assert body.children.any(it.text == '12 / 16')
	free_tree(tree)

	os.write_file(policy_file, '1\n')!
	os.write_file(freeze_file, '1\n')!
	app.groups.sample(&app.monitor, proc_root)
	assert app.groups.rows[0].live?.oom_policy? == .whole_group
	assert app.groups.rows[0].live?.local_freeze == ?bool(true)
	begin_frame_elements()
	narrow := app.groups.build(440, app.groups.content_height(), 120, 400)
	limit_top := f64(activity_group_top + 180)
	assert narrow.children.any(it.text == tr('activity.groups.disk_limit_devices')
		&& it.frame.y == limit_top && it.frame.x + it.frame.width <= 220)
	assert narrow.children.any(it.text == '2' && it.frame.y == limit_top + 18 && it.frame.x < 220)
	periods_top := f64(activity_group_top + 260)
	assert narrow.children.any(it.text == tr('activity.groups.cpu_periods_elapsed')
		&& it.frame.y == periods_top && it.frame.x + it.frame.width <= 220)
	assert narrow.children.any(it.text == '29' && it.frame.y == periods_top + 18 && it.frame.x < 220)
	descendants_top := f64(activity_group_top + 300)
	assert narrow.children.any(it.text == tr('activity.groups.descendants')
		&& it.frame.y == descendants_top && it.frame.x >= 220 && it.frame.x + it.frame.width <= 440)
	assert narrow.children.any(it.text == '6' && it.frame.y == descendants_top + 18 && it.frame.x >= 220)
	oom_top := f64(activity_group_top + 460)
	assert narrow.children.any(it.text == tr('activity.groups.memory_oom_events')
		&& it.frame.y == oom_top && it.frame.x + it.frame.width <= 220)
	assert narrow.children.any(it.text == tr('activity.groups.memory_oom_targets')
		&& it.frame.y == oom_top && it.frame.x >= 220 && it.frame.x + it.frame.width <= 440)
	assert narrow.children.any(it.text == '0' && it.frame.y == oom_top + 18 && it.frame.x < 220)
	assert narrow.children.any(it.text == '3' && it.frame.y == oom_top + 18 && it.frame.x >= 220)
	assert narrow.children.any(it.text == tr('activity.groups.memory_oom_policy')
		&& it.frame.y == oom_top + 40 && it.frame.x + it.frame.width <= 220)
	assert narrow.children.any(it.text == tr('activity.groups.memory_oom_whole_group')
		&& it.frame.y == oom_top + 58 && it.frame.x + it.frame.width <= 220)
	assert narrow.children.any(it.text == tr('activity.groups.swap_limit_events')
		&& it.frame.y == oom_top + 80 && it.frame.x >= 220 && it.frame.x + it.frame.width <= 440)
	topology_top := f64(activity_group_top + 660)
	assert narrow.children.any(it.text == tr('activity.groups.descendant_limit')
		&& it.frame.y == topology_top && it.frame.x + it.frame.width <= 220)
	assert narrow.children.any(it.text == tr('activity.groups.depth_limit')
		&& it.frame.y == topology_top && it.frame.x >= 220 && it.frame.x + it.frame.width <= 440)
	assert narrow.children.any(it.text == '17' && it.frame.y == topology_top + 18 && it.frame.x < 220)
	assert narrow.children.any(it.text == '3' && it.frame.y == topology_top + 18 && it.frame.x >= 220)
	freeze_top := topology_top + 40
	assert narrow.children.any(it.text == tr('activity.groups.local_freeze')
		&& it.frame.y == freeze_top && it.frame.x + it.frame.width <= 220)
	assert narrow.children.any(it.text == tr('activity.groups.freeze_on')
		&& it.frame.y == freeze_top + 18 && it.frame.x + it.frame.width <= 220)
	assert narrow.children.any(it.text == tr('activity.groups.disk_limit_types')
		&& it.frame.y == freeze_top && it.frame.x >= 220 && it.frame.x + it.frame.width <= 440)
	assert narrow.children.any(it.text == tr('activity.groups.disk_limit_both_rates')
		&& it.frame.y == freeze_top + 18 && it.frame.x >= 220 && it.frame.x + it.frame.width <= 440)
	free_tree(narrow)
	for invalid in ['', '0', '2\n', '0\n1\n']! {
		os.write_file(freeze_file, invalid)!
		app.groups.sample(&app.monitor, proc_root)
		assert app.groups.rows[0].live?.local_freeze == none
		assert app.groups.rows[0].local_freeze_label() == '—'
	}
	os.rm(freeze_file)!
	app.groups.sample(&app.monitor, proc_root)
	assert app.groups.rows[0].live?.local_freeze == none
	os.symlink(misleading + '/batch/cgroup.freeze', freeze_file)!
	app.groups.sample(&app.monitor, proc_root)
	assert app.groups.rows[0].live?.local_freeze == none

	os.write_file(descendant_limit_file, '0\n')!
	os.write_file(depth_limit_file, 'max\n')!
	app.groups.sample(&app.monitor, proc_root)
	assert app.groups.rows[0].live?.topology.max_descendants == ?u64(0)
	assert app.groups.rows[0].live?.topology.max_depth == ?u64(max_u64)
	begin_frame_elements()
	limits := app.groups.build(440, app.groups.content_height(), 420, 320)
	assert limits.children.any(it.text == '0' && it.frame.y == topology_top + 18 && it.frame.x < 220)
	assert limits.children.any(it.text == tr('activity.groups.unlimited')
		&& it.frame.y == topology_top + 18 && it.frame.x >= 220)
	free_tree(limits)
	for invalid in ['', '-1\n', 'max', '4', '4\n5\n', '18446744073709551616\n', '3'.repeat(32)] {
		os.write_file(descendant_limit_file, invalid)!
		app.groups.sample(&app.monitor, proc_root)
		assert app.groups.rows[0].live?.topology.max_descendants == none
		assert app.groups.rows[0].descendant_limit_text == '—'
		assert app.groups.rows[0].live?.topology.max_depth == ?u64(max_u64)
	}
	os.rm(descendant_limit_file)!
	app.groups.sample(&app.monitor, proc_root)
	assert app.groups.rows[0].live?.topology.max_descendants == none
	os.write_file(descendant_limit_file, '12\n')!
	os.rm(depth_limit_file)!
	os.symlink(misleading + '/batch/cgroup.max.depth', depth_limit_file)!
	app.groups.sample(&app.monitor, proc_root)
	assert app.groups.rows[0].live?.topology.max_depth == none && app.groups.rows[0].depth_limit_text == '—'
	assert app.groups.rows[0].live?.topology.max_descendants == ?u64(12)

	os.write_file(topology_file, 'nr_descendants 0\nnr_dying_descendants 9\n')!
	app.groups.sample(&app.monitor, proc_root)
	assert app.groups.rows[0].live?.descendants == ?u64(0)
	assert app.groups.rows[0].descendants_text == '0'
	for invalid in ['nr_dying_descendants 9\n', 'nr_descendants -1\n', 'nr_descendants 5',
		'nr_descendants 1\nnr_descendants 2\n', 'nr_descendants 18446744073709551616\n',
		'nr_descendants 9\n' + 'X'.repeat(256)] {
		os.write_file(topology_file, invalid)!
		app.groups.sample(&app.monitor, proc_root)
		assert app.groups.rows[0].live?.descendants == none
		assert app.groups.rows[0].descendants_text == '—'
	}
	os.rm(topology_file)!
	app.groups.sample(&app.monitor, proc_root)
	assert app.groups.rows[0].descendants_text == '—'
	os.symlink(misleading + '/batch/cgroup.stat', topology_file)!
	app.groups.sample(&app.monitor, proc_root)
	assert app.groups.rows[0].descendants_text == '—'
	assert app.groups.rows[0].count_text == '12 / 16'

	os.write_file(policy_file, '2\n')!
	app.groups.sample(&app.monitor, proc_root)
	assert app.groups.rows[0].memory_oom_policy_label() == '—'
	assert app.groups.rows[0].memory_oom_events_text == '0'
	assert app.groups.rows[0].memory_oom_targets_text == '3'
	os.write_file(policy_file, '1\n')!
	os.rename(policy_file, policy_file + '.moved')!
	os.symlink(policy_file + '.moved', policy_file)!
	app.groups.sample(&app.monitor, proc_root)
	assert app.groups.rows[0].memory_oom_policy_label() == '—'
	os.rm(policy_file)!
	os.rename(policy_file + '.moved', policy_file)!
	os.write_file(oom_file, 'oom 5\noom_kill -1\n')!
	app.groups.sample(&app.monitor, proc_root)
	assert app.groups.rows[0].memory_oom_events_text == '5'
	assert app.groups.rows[0].memory_oom_targets_text == '—'
	assert app.groups.rows[0].memory_oom_policy_label() == tr('activity.groups.memory_oom_whole_group')
	assert app.groups.rows[0].live?.memory_bytes? == 4194304
	os.rename(oom_file, oom_file + '.moved')!
	os.symlink(oom_file + '.moved', oom_file)!
	app.groups.sample(&app.monitor, proc_root)
	assert app.groups.rows[0].memory_oom_events_text == '—'
	assert app.groups.rows[0].memory_oom_targets_text == '—'

	os.write_file(swap_file, '0\n')!
	os.write_file(swap_limit_file, 'max\n')!
	os.write_file(memory_file, pressure_snapshot.replace('swap_max_events 27\n', 'swap_max_events 0\n'))!
	app.groups.sample(&app.monitor, proc_root)
	assert app.groups.rows[0].swap_text == human_size(0)
	assert app.groups.rows[0].live?.swap.max_bytes? == max_u64
	assert app.groups.rows[0].swap_limit_events_text == '0'
	begin_frame_elements()
	unlimited_tree := app.build(ui2.rect(0, 0, 900, 460))!
	unlimited := activity_views_element(unlimited_tree, 'activity.groups') or { panic('missing group summary') }
	assert unlimited.children.filter(it.text == tr('activity.groups.unlimited')).len == 2
	free_tree(unlimited_tree)
	os.write_file(swap_limit_file, '0\n')!
	for invalid in ['max\n', ' 1\n', '-1\n', '1', '1\n2\n', '18446744073709551616\n']! {
		os.write_file(swap_file, invalid)!
		app.groups.sample(&app.monitor, proc_root)
		assert app.groups.rows[0].swap_text == '—'
		assert app.groups.rows[0].swap_limit_text == human_size(0)
		assert app.groups.rows[0].live?.memory_bytes? == 4194304
	}
	os.write_file(swap_file, '4096\n')!
	for invalid in ['max', 'max\n0\n', '0\r\n', '18446744073709551616\n', '1'.repeat(32)] {
		os.write_file(swap_limit_file, invalid)!
		app.groups.sample(&app.monitor, proc_root)
		assert app.groups.rows[0].swap_text == human_size(4096)
		assert app.groups.rows[0].swap_limit_text == '—'
	}
	os.rename(swap_file, swap_file + '.moved')!
	os.symlink(swap_file + '.moved', swap_file)!
	os.rm(swap_limit_file)!
	app.groups.sample(&app.monitor, proc_root)
	assert app.groups.rows[0].live?.swap.bytes == none
	assert app.groups.rows[0].live?.swap.max_bytes == none
	assert app.groups.rows[0].swap_text == '—' && app.groups.rows[0].swap_limit_text == '—'
	assert app.groups.rows[0].swap_limit_events_text == '0'
	os.write_file(memory_file, pressure_snapshot.replace('swap_max_events 27\n', ''))!
	app.groups.sample(&app.monitor, proc_root)
	assert app.groups.rows[0].swap_limit_events_text == '—'

	os.write_file(tasks_file, '0\n')!
	os.write_file(limit_file, 'max\n')!
	app.groups.sample(&app.monitor, proc_root)
	assert app.groups.rows[0].tasks_text == '0'
	assert app.groups.rows[0].task_limit_label() == tr('activity.groups.unlimited')
	os.write_file(limit_file, '0\n')!
	app.groups.sample(&app.monitor, proc_root)
	assert app.groups.rows[0].task_limit_label() == '0'
	for invalid in [' 1\n', '2', '-1\n', '3\n4\n', '18446744073709551616\n']! {
		os.write_file(tasks_file, invalid)!
		app.groups.sample(&app.monitor, proc_root)
		assert app.groups.rows[0].tasks_text == '—'
		assert app.groups.rows[0].task_limit_label() == '0'
	}
	os.write_file(tasks_file, '1\n')!
	for invalid in ['max', 'max\n0\n', '9223372036854775808\n', 'x'.repeat(32)] {
		os.write_file(limit_file, invalid)!
		app.groups.sample(&app.monitor, proc_root)
		assert app.groups.rows[0].tasks_text == '1'
		assert app.groups.rows[0].task_limit_label() == '—'
	}
	os.write_file(limit_file, '9223372036854775807\n')!
	os.rename(tasks_file, tasks_file + '.moved')!
	os.symlink(tasks_file + '.moved', tasks_file)!
	app.groups.sample(&app.monitor, proc_root)
	assert app.groups.rows[0].tasks_text == '—'
	assert app.groups.rows[0].task_limit_label() == '9223372036854775807'

	os.write_file(peak_file, '0\n')!
	os.write_file(denials_file, 'max 0\n')!
	app.groups.sample(&app.monitor, proc_root)
	assert app.groups.rows[0].task_peak_text == '0' && app.groups.rows[0].task_denials_text == '0'
	for invalid in ['max  1\n', 'max -1\n', 'max 2', 'max 3\nmax 4\n', 'max 18446744073709551616\n',
		'other 5\n']! {
		os.write_file(denials_file, invalid)!
		app.groups.sample(&app.monitor, proc_root)
		assert app.groups.rows[0].task_peak_text == '0'
		assert app.groups.rows[0].task_denials_text == '—'
	}
	os.write_file(denials_file, 'max 18446744073709551615\n')!
	os.write_file(peak_file, '18446744073709551616\n')!
	app.groups.sample(&app.monitor, proc_root)
	assert app.groups.rows[0].task_peak_text == '—'
	assert app.groups.rows[0].task_denials_text == '18446744073709551615'
	os.rename(denials_file, denials_file + '.moved')!
	os.symlink(denials_file + '.moved', denials_file)!
	os.rm(peak_file)!
	app.groups.sample(&app.monitor, proc_root)
	assert app.groups.rows[0].task_peak_text == '—' && app.groups.rows[0].task_denials_text == '—'

	for invalid in [pressure_snapshot.replace('warning', 'unknown'), pressure_snapshot + 'level normal\n',
		pressure_snapshot.replace('io_throttled_events 0\n', ''),
		pressure_snapshot.replace('cpu_throttled_events 42', 'cpu_throttled_events 18446744073709551616'),
		pressure_snapshot + 'io_throttled_events 5\n'] {
		os.write_file(memory_file, invalid)!
		app.groups.sample(&app.monitor, proc_root)
		assert app.groups.rows[0].live?.memory_bytes? == 4194304
		assert app.groups.rows[0].live?.pressure == none
		assert app.groups.rows[0].pressure_text() == '—'
		assert app.groups.rows[0].cpu_throttles_text == '—' && app.groups.rows[0].io_throttles_text == '—'
	}
	os.write_file(memory_file, pressure_snapshot.replace('warning', 'critical'))!
	app.groups.sample(&app.monitor, proc_root)
	assert app.groups.rows[0].pressure_text() == tr('activity.resources.pressure.critical')
	assert app.groups.rows[0].cpu_throttles_text == '42' && app.groups.rows[0].io_throttles_text == '0'
	for invalid in ['memory_max -1\n', 'memory_max  5\n', 'memory_max 18446744073709551616\n',
		'memory_max 5\nmemory_max 6\n', '']! {
		os.write_file(memory_file, pressure_snapshot.replace('memory_max 18446744073709551615\n',
			invalid))!
		app.groups.sample(&app.monitor, proc_root)
		assert app.groups.rows[0].live?.memory.max_bytes == none
		assert app.groups.rows[0].memory_limit_text == '—'
		assert app.groups.rows[0].memory_high_text == human_size(2097152)
		assert app.groups.rows[0].memory_high_events_text == '7'
		assert app.groups.rows[0].memory_limit_events_text == '0'
	}
	os.write_file(memory_file, pressure_snapshot.replace('memory_max 18446744073709551615\n',
		'memory_max 8388608\n').replace('memory_high_events 7\n', ''))!
	app.groups.sample(&app.monitor, proc_root)
	assert app.groups.rows[0].memory_limit_text == human_size(8388608)
	assert app.groups.rows[0].memory_high_events_text == '—'

	for invalid in ['user_usec 5\n', 'usage_usec -5\n', 'usage_usec 7', 'usage_usec 7 extra\n',
		'usage_usec 18446744073709552\n', 'usage_usec 18446744073709551616\n']! {
		os.write_file(cpu_file, invalid)!
		app.groups.sample(&app.monitor, proc_root)
		assert app.groups.rows[0].live?.cpu_ns == none
		assert app.groups.rows[0].cpu_text == '2.50 s'
	}
	for unavailable in ['', 'throttled_usec -1\n', 'throttled_usec 7', 'throttled_usec 7 extra\n',
		'throttled_usec  7\n', 'throttled_usec 7\nthrottled_usec 8\n',
		'throttled_usec 18446744073709552\n', 'throttled_usec 18446744073709551616\n']! {
		os.write_file(cpu_file, 'usage_usec 9250000\n' + unavailable)!
		app.groups.sample(&app.monitor, proc_root)
		assert app.groups.rows[0].live?.cpu_ns? == 9_250_000_000
		assert app.groups.rows[0].live?.cpu_throttled_ns == none
		assert app.groups.rows[0].cpu_throttle_time_text == '—'
		assert app.groups.rows[0].cpu_periods_elapsed_text == '—'
	}
	os.write_file(cpu_file, 'usage_usec 0\nthrottled_usec 7\n')!
	app.groups.sample(&app.monitor, proc_root)
	assert app.groups.rows[0].cpu_throttle_time_text == '7 µs'
	assert app.groups.rows[0].cpu_user_text == '—' && app.groups.rows[0].cpu_system_text == '—'
	os.write_file(cpu_file, 'usage_usec 7\nuser_usec 0\nsystem_usec 7\n')!
	app.groups.sample(&app.monitor, proc_root)
	assert app.groups.rows[0].cpu_user_text == '0.00 s' && app.groups.rows[0].cpu_system_text == '7 µs'
	os.write_file(cpu_file, 'usage_usec 0\nnr_periods 0\nthrottled_usec 0\n')!
	app.groups.sample(&app.monitor, proc_root)
	assert app.groups.rows[0].live?.cpu_ns? == 0
	assert app.groups.rows[0].live?.cpu_throttled_ns? == 0 && app.groups.rows[0].cpu_throttle_time_text == '0.00 s'
	assert app.groups.rows[0].live?.cpu_periods_elapsed? == 0 && app.groups.rows[0].cpu_periods_elapsed_text == '0'
	os.write_file(cpu_limit_file, 'max 50000\n')!
	app.groups.sample(&app.monitor, proc_root)
	assert app.groups.rows[0].cpu_quota_label() == tr('activity.groups.unlimited')
	assert app.groups.rows[0].cpu_period_text == '50000 µs'
	os.write_file(cpu_limit_file, 'max 50000')!
	app.groups.sample(&app.monitor, proc_root)
	assert app.groups.rows[0].live?.cpu_limit == none
	assert app.groups.rows[0].cpu_quota_label() == '—' && app.groups.rows[0].cpu_period_text == '—'
	assert app.groups.rows[0].live?.cpu_throttled_ns? == 0
	for invalid in ['memory_max 7\n', 'memory_current -5\n', 'memory_current 7',
		'memory_current 7 extra\n', 'memory_current 7\nmemory_current 8\n',
		'memory_current 18446744073709551616\n', 'memory_current 7\n' + 'x'.repeat(768)] {
		os.write_file(memory_file, invalid)!
		app.groups.sample(&app.monitor, proc_root)
		assert app.groups.rows[0].live?.memory_bytes == none
		assert app.groups.rows[0].live?.cpu_ns? == 0
		assert app.groups.rows[0].memory_text == human_size(8192)
	}
	os.write_file(memory_file, 'memory_current 0\n')!
	app.groups.sample(&app.monitor, proc_root)
	assert app.groups.rows[0].live?.memory_bytes? == 0
	assert app.groups.rows[0].memory_peak_text == '—'
	os.write_file(memory_file, 'memory_current 0\nmemory_peak 0\n')!
	app.groups.sample(&app.monitor, proc_root)
	assert app.groups.rows[0].memory_peak_text == human_size(0)
	os.write_file(disk_limit_file, '')!
	app.groups.sample(&app.monitor, proc_root)
	assert app.groups.rows[0].disk_limit_devices_text == '0'
	assert app.groups.rows[0].disk_limit_types_label() == tr('activity.groups.disk_limit_none')
	os.write_file(disk_limit_file, '8:0 rbps=1 wbps=max riops=max wiops=max\n')!
	app.groups.sample(&app.monitor, proc_root)
	assert app.groups.rows[0].disk_limit_devices_text == '1'
	assert app.groups.rows[0].disk_limit_types_label() == tr('activity.groups.disk_limit_byte_rate')
	os.write_file(disk_limit_file, '8:0 rbps=max wbps=max riops=max wiops=1\n')!
	app.groups.sample(&app.monitor, proc_root)
	assert app.groups.rows[0].disk_limit_devices_text == '1'
	assert app.groups.rows[0].disk_limit_types_label() == tr('activity.groups.disk_limit_operation_rate')
	os.write_file(disk_limit_file, '8:0 rbps=0 wbps=max riops=max wiops=max\n')!
	app.groups.sample(&app.monitor, proc_root)
	assert app.groups.rows[0].disk_limit_devices_text == '—'
	assert app.groups.rows[0].disk_limit_types_label() == '—'
	assert app.groups.rows[0].disk_read_ops_text == '1' && app.groups.rows[0].disk_write_ops_text == '2'
	os.write_file(disk_limit_file, disk_limits)!
	os.rename(disk_limit_file, disk_limit_file + '.moved')!
	os.symlink(disk_limit_file + '.moved', disk_limit_file)!
	app.groups.sample(&app.monitor, proc_root)
	assert app.groups.rows[0].disk_limit_devices_text == '—'
	assert app.groups.rows[0].disk_limit_types_label() == '—'
	assert app.groups.rows[0].disk_read_ops_text == '1' && app.groups.rows[0].disk_write_ops_text == '2'
	os.rm(disk_limit_file)!
	os.rename(disk_limit_file + '.moved', disk_limit_file)!
	for invalid in ['8:0 rbytes=5 wbytes=0 rios=1 wios=0', 'x'.repeat(activity_group_read_limit)] {
		os.write_file(disk_file, invalid)!
		app.groups.sample(&app.monitor, proc_root)
		assert app.groups.rows[0].live?.disk_io == none
		assert app.groups.rows[0].disk_read_text == '—' && app.groups.rows[0].disk_write_text == '—'
		assert app.groups.rows[0].disk_read_ops_text == '—' && app.groups.rows[0].disk_write_ops_text == '—'
		assert app.groups.rows[0].disk_limit_devices_text == '2'
		assert app.groups.rows[0].disk_limit_types_label() == tr('activity.groups.disk_limit_both_rates')
	}
	os.write_file(disk_file, '')!
	app.groups.sample(&app.monitor, proc_root)
	assert app.groups.rows[0].live?.disk_io?.read_bytes == 0
	assert app.groups.rows[0].disk_write_text == human_size(0)
	assert app.groups.rows[0].disk_read_ops_text == '0' && app.groups.rows[0].disk_write_ops_text == '0'
	os.rename(disk_file, disk_file + '.moved')!
	os.symlink(disk_file + '.moved', disk_file)!
	app.groups.sample(&app.monitor, proc_root)
	assert app.groups.rows[0].live?.disk_io == none
	assert app.groups.rows[0].count_text == '12 / 16'
	os.rename(memory_file, memory_file + '.moved')!
	os.symlink(memory_file + '.moved', memory_file)!
	app.groups.sample(&app.monitor, proc_root)
	assert app.groups.rows[0].live?.memory_bytes == none
	assert app.groups.rows[0].live?.pressure == none
	assert app.groups.rows[0].live?.memory.high_bytes == none
	assert app.groups.rows[0].live?.memory.max_bytes == none
	assert app.groups.rows[0].live?.memory.high_events == none
	assert app.groups.rows[0].live?.memory.max_events == none
	assert app.groups.rows[0].count_text == '12 / 16'
	os.rename(cpu_file, cpu_file + '.moved')!
	os.symlink(cpu_file + '.moved', cpu_file)!
	app.groups.sample(&app.monitor, proc_root)
	assert app.groups.rows[0].live?.cpu_ns == none
	assert app.groups.rows[0].live?.cpu_user_ns == none && app.groups.rows[0].live?.cpu_system_ns == none
	assert app.groups.rows[0].live?.cpu_throttled_ns == none
	assert app.groups.rows[0].live?.cpu_periods_elapsed == none
	assert app.groups.rows[0].count_text == '12 / 16'
	begin_frame_elements()
	sampled_tree := app.build(ui2.rect(0, 0, 900, 460))!
	sampled := activity_views_element(sampled_tree, 'activity.groups') or { panic('missing group summary') }
	assert sampled.children.any(it.text == tr('activity.groups.sampled_cpu'))
	assert sampled.children.any(it.text == tr('activity.groups.rss'))
	free_tree(sampled_tree)

	os.write_file(source, '7 ${info.dev} ${info.inode}\n0::/batch\n')!
	app.groups.sample(&app.monitor, proc_root)
	assert app.groups.rows[0].live == none && app.groups.rows[0].count_text == '1'
	assert app.groups.rows[0].task_limit_label() == '—'
	os.write_file(source, '6 ${info.dev} ${info.inode}\n0::/unrelated\n')!
	app.groups.sample(&app.monitor, proc_root)
	assert app.groups.rows[0].live == none
	os.write_file(source, '6 ${info.dev} ${info.inode}\n0::/batch\n')!
	os.write_file(count_file, 'direct 12\nsubtree 3\n')!
	app.groups.sample(&app.monitor, proc_root)
	assert app.groups.rows[0].live == none
	os.write_file(count_file, 'direct 12\nsubtree 16\n')!
	os.rename(count_file, count_file + '.moved')!
	os.symlink(count_file + '.moved', count_file)!
	app.groups.sample(&app.monitor, proc_root)
	assert app.groups.rows[0].live == none
	begin_frame_elements()
	fallback_tree := app.build(ui2.rect(0, 0, 900, 460))!
	fallback := activity_views_element(fallback_tree, 'activity.groups') or { panic('missing fallback') }
	assert fallback.children.any(it.text == tr('activity.groups.sampled_count'))
	free_tree(fallback_tree)
}

fn test_activity_groups_distinguish_global_root_from_group_namespace_root() ! {
	workspace := os.join_path(os.temp_dir(), 'vinix-activity-group-root-${os.getpid()}')
	os.mkdir(workspace)!
	defer { os.rmdir_all(workspace) or {} }
	count_file := workspace + '/' + activity_group_count_file
	os.write_file(count_file, 'direct 12\nsubtree 16\n')!
	os.write_file(workspace + '/cpu.stat', 'usage_usec 0\nuser_usec 0\nsystem_usec 0\nnr_periods 0\nthrottled_usec 0\n')!
	os.write_file(workspace + '/io.stat', '')!
	os.write_file(workspace + '/pids.current', '42\n')!
	os.write_file(workspace + '/pids.peak', '68\n')!
	os.write_file(workspace + '/pids.events', 'max 6\n')!
	os.write_file(workspace + '/memory.swap.current', '8192\n')!
	info := os.stat(count_file)!
	identity := ActivityGroupIdentity{u64(info.dev), u64(info.inode)}
	mut buffer := []u8{len: activity_group_read_limit}
	defer { unsafe { buffer.free() } }
	assert activity_group_read_accounting(workspace, identity, true, buffer.data)?.cpu_ns == none
	assert activity_group_read_accounting(workspace, identity, true, buffer.data)?.cpu_user_ns == none
	assert activity_group_read_accounting(workspace, identity, true, buffer.data)?.cpu_system_ns == none
	assert activity_group_read_accounting(workspace, identity, true, buffer.data)?.cpu_throttled_ns == none
	assert activity_group_read_accounting(workspace, identity, true, buffer.data)?.cpu_periods_elapsed == none
	assert activity_group_read_accounting(workspace, identity, true, buffer.data)?.cpu_limit == none
	assert activity_group_read_accounting(workspace, identity, true, buffer.data)?.disk_io == none
	assert activity_group_read_accounting(workspace, identity, true, buffer.data)?.disk_limits == none
	global := activity_group_read_accounting(workspace, identity, true, buffer.data)?.tasks
	assert global.current == none && global.limit == none && global.peak == none && global.denials == none
	assert activity_group_read_accounting(workspace, identity, true, buffer.data)?.swap.bytes == none
	assert activity_group_read_accounting(workspace, identity, true, buffer.data)?.swap_limit_events == none
	assert activity_group_read_accounting(workspace, identity, true, buffer.data)?.memory_peak_bytes == none
	assert activity_group_read_accounting(workspace, identity, true, buffer.data)?.memory_oom ==
		activitygroupio.MemoryOomEvents{}
	assert activity_group_read_accounting(workspace, identity, true, buffer.data)?.oom_policy == none
	os.write_file(workspace + '/cpu.max', 'max 100000\n')!
	os.write_file(workspace + '/io.max', '')!
	os.write_file(workspace + '/pids.max', '64\n')!
	os.write_file(workspace + '/memory.swap.max', '65536\n')!
	os.write_file(workspace + '/memory.events', 'oom 1\noom_kill 4\n')!
	os.write_file(workspace + '/memory.oom.group', '1\n')!
	os.write_file(workspace + '/resource.pressure', 'memory_current 4096\nmemory_peak 8192\nswap_max_events 4\n')!
	assert activity_group_read_accounting(workspace, identity, true, buffer.data)?.memory_peak_bytes? == 8192
	assert activity_group_read_accounting(workspace, identity, true, buffer.data)?.oom_policy? == .whole_group
	oom := activity_group_read_accounting(workspace, identity, true, buffer.data)?.memory_oom
	assert oom.events? == 1 && oom.kill_targets? == 4
	assert activity_group_read_accounting(workspace, identity, true, buffer.data)?.cpu_ns? == 0
	assert activity_group_read_accounting(workspace, identity, true, buffer.data)?.cpu_user_ns? == 0
	assert activity_group_read_accounting(workspace, identity, true, buffer.data)?.cpu_system_ns? == 0
	assert activity_group_read_accounting(workspace, identity, true, buffer.data)?.cpu_throttled_ns? == 0
	assert activity_group_read_accounting(workspace, identity, true, buffer.data)?.cpu_periods_elapsed? == 0
	root_cpu_limit := activity_group_read_accounting(workspace, identity, true, buffer.data)?.cpu_limit?
	assert root_cpu_limit.quota_us == none && root_cpu_limit.period_us == 100000
	assert activity_group_read_accounting(workspace, identity, true, buffer.data)?.disk_io? == activitygroupio.DiskIo{}
	assert activity_group_read_accounting(workspace, identity, true, buffer.data)?.disk_limits? == activitygroupio.DiskLimits{}
	os.rename(workspace + '/io.max', workspace + '/moved.io.max')!
	os.symlink(workspace + '/moved.io.max', workspace + '/io.max')!
	assert activity_group_read_accounting(workspace, identity, true, buffer.data)?.disk_limits == none
	assert activity_group_read_accounting(workspace, identity, true, buffer.data)?.disk_io? == activitygroupio.DiskIo{}
	tasks := activity_group_read_accounting(workspace, identity, true, buffer.data)?.tasks
	assert tasks.current? == 42 && tasks.limit? == 64
	assert tasks.peak? == 68 && tasks.denials? == 6
	swap := activity_group_read_accounting(workspace, identity, true, buffer.data)?.swap
	assert swap.bytes? == 8192 && swap.max_bytes? == 65536
	assert activity_group_read_accounting(workspace, identity, true, buffer.data)?.swap_limit_events? == 4
}

fn test_activity_group_labels_are_available_in_each_desktop_language() {
	fonts := load_fonts()
	for language in desktop_languages {
		table := desktop_translations[language.code()]
		assert table['activity.groups.disk_read_ops'] != table['activity.inspector.io.disk_read']
		assert table['activity.groups.disk_write_ops'] != table['activity.inspector.io.disk_write']
		assert table['activity.groups.memory_oom_largest_process'] != table['activity.groups.memory_oom_whole_group']
		assert table['activity.groups.cpu_user_time'] != table['activity.groups.cpu_system_time']
		assert table['activity.groups.cpu_period'] != table['activity.groups.cpu_periods_elapsed']
		assert table['activity.groups.live_memory'] != table['activity.groups.memory_peak']
		assert table['activity.groups.freeze_on'] != table['activity.groups.freeze_off']
		for key in ['activity.view.groups', 'activity.groups.scope', 'activity.groups.skipped',
			'activity.groups.rss', 'activity.groups.live_count', 'activity.groups.sampled_count',
			'activity.groups.live_cpu', 'activity.groups.sampled_cpu', 'activity.groups.live_memory', 'activity.groups.memory_peak',
			'activity.groups.cpu_user_time', 'activity.groups.cpu_system_time',
			'activity.groups.memory_pressure', 'activity.groups.cpu_throttles', 'activity.groups.cpu_throttle_time',
			'activity.groups.cpu_quota', 'activity.groups.cpu_period', 'activity.groups.cpu_periods_elapsed',
			'activity.groups.io_throttles', 'activity.groups.descendants',
			'activity.groups.descendant_limit', 'activity.groups.depth_limit',
			'activity.groups.local_freeze', 'activity.groups.freeze_on', 'activity.groups.freeze_off',
			'activity.groups.memory_high', 'activity.groups.memory_limit', 'activity.groups.memory_high_events',
			'activity.groups.memory_limit_events', 'activity.groups.unlimited',
			'activity.groups.memory_oom_events', 'activity.groups.memory_oom_targets',
			'activity.groups.memory_oom_policy', 'activity.groups.memory_oom_largest_process',
			'activity.groups.memory_oom_whole_group',
			'activity.groups.swap', 'activity.groups.swap_limit', 'activity.groups.swap_limit_events',
			'activity.groups.tasks', 'activity.groups.task_limit',
			'activity.groups.task_peak', 'activity.groups.task_denials',
			'activity.resources.pressure.normal', 'activity.resources.pressure.high',
			'activity.resources.pressure.critical',
			'activity.inspector.io.disk_read', 'activity.inspector.io.disk_write',
			'activity.groups.disk_read_ops', 'activity.groups.disk_write_ops',
			'activity.groups.disk_limit_devices', 'activity.groups.disk_limit_types',
			'activity.groups.disk_limit_byte_rate', 'activity.groups.disk_limit_operation_rate',
			'activity.groups.disk_limit_both_rates', 'activity.groups.disk_limit_none']! {
			text := table[key]
			assert text != ''
			assert text.contains('{0}') == (key == 'activity.groups.skipped')
			if key in ['activity.groups.disk_limit_devices', 'activity.groups.disk_limit_types',
				'activity.groups.cpu_user_time', 'activity.groups.cpu_system_time',
				'activity.groups.memory_peak', 'activity.groups.cpu_periods_elapsed',
				'activity.groups.swap_limit_events', 'activity.groups.descendants',
				'activity.groups.descendant_limit', 'activity.groups.depth_limit', 'activity.groups.local_freeze']! {
				for face in fonts {
					if face.size == 11 && face.raster_scale == 1 && !face.bold && !face.mono {
						assert face.text_width(text) <= 208, '${language.code()} ${key}: label exceeds its column'
					}
				}
			}
			if key in ['activity.groups.disk_limit_byte_rate', 'activity.groups.disk_limit_operation_rate',
				'activity.groups.disk_limit_both_rates', 'activity.groups.disk_limit_none']! {
				for face in fonts {
					if face.size == 12 && face.raster_scale == 1 && !face.bold && !face.mono {
						assert face.text_width(text) <= 208, '${language.code()} ${key}: value exceeds its column'
					}
				}
			}
			for letter in text.runes() {
				if letter in [` `, ` `] { continue }
				for face in fonts {
					glyph := face.glyph_for(u32(letter))
					assert glyph.width > 0 && glyph.height > 0, '${language.code()} ${key}: no glyph for ${letter}'
				}
			}
		}
	}
}
