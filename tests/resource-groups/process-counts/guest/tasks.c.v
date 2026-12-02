// SPDX-License-Identifier: GPL-2.0-or-later
module main

import desktop.activitygroupio
import os

#include <sys/mount.h>
#include <unistd.h>

fn read_group_tasks(path string, root_path bool) !activitygroupio.TaskSnapshot {
	directory := open_group(path)!
	defer { C.close(directory) }
	device := u64(os.stat(path + counts_name)!.dev)
	mut data := [32]u8{}
	return activitygroupio.task_snapshot(directory, device, root_path, &data[0])
}

fn expect_group_tasks(path string, root_path bool, expected u64, limit i64) ! {
	snapshot := read_group_tasks(path, root_path)!
	current := snapshot.current or { return error('${path}: missing task count') }
	maximum := snapshot.limit or { return error('${path}: missing task limit') }
	if current != expected || maximum != limit {
		return error('${path}: tasks and limit ${current}/${maximum}, expected ${expected}/${limit}')
	}
}

fn expect_group_task_history(path string, expected_peak u64, expected_denials u64) ! {
	snapshot := read_group_tasks(path, false)!
	peak := snapshot.peak or { return error('${path}: missing task peak') }
	denials := snapshot.denials or { return error('${path}: missing task quota denials') }
	if peak != expected_peak || denials != expected_denials {
		return error('${path}: task peak and denials ${peak}/${denials}, expected ${expected_peak}/${expected_denials}')
	}
}

fn check_task_control_mounts() ! {
	root := open_group(hierarchy)!
	defer { C.close(root) }
	directory := open_group(parent)!
	defer { C.close(directory) }
	device := u64(os.stat(parent + counts_name)!.dev)
	mut data := [32]u8{}
	global := activitygroupio.task_snapshot(root, device, true, &data[0])
	if global.current != none || global.limit != none || global.peak != none || global.denials != none {
		return error('global root unexpectedly displayed group tasks')
	}
	for name in ['pids.current', 'pids.max', 'pids.peak', 'pids.events']! {
		source := sibling + '/' + name
		target := parent + '/' + name
		if C.mount(&char(source.str), &char(target.str), unsafe { nil }, u64(C.MS_BIND), unsafe { nil }) != 0 {
			return error('bind task control ${name}: errno ${last_error()}')
		}
		snapshot := activitygroupio.task_snapshot(directory, device, false, &data[0])
		if C.umount2(&char(target.str), 0) != 0 {
			return error('unmount task control ${name}: errno ${last_error()}')
		}
		if (snapshot.current == none) != (name == 'pids.current')
			|| (snapshot.limit == none) != (name == 'pids.max')
			|| (snapshot.peak == none) != (name == 'pids.peak')
			|| (snapshot.denials == none) != (name == 'pids.events') {
			return error('accepted a substituted task control or lost the verified sibling: ${name}')
		}
	}
	report('HWTEST CASE task controls reject all four same-device binds and skip the global root PASS')
}
