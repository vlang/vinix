// SPDX-License-Identifier: GPL-2.0-or-later
module main

import desktop.activitygroupio
import os

#include <sys/mount.h>
#include <unistd.h>

fn expect_group_tasks(path string, root_path bool, expected u64, limit i64) ! {
	directory := open_group(path)!
	defer { C.close(directory) }
	device := u64(os.stat(path + counts_name)!.dev)
	mut data := [32]u8{}
	snapshot := activitygroupio.task_snapshot(directory, device, root_path, &data[0])
	current := snapshot.current or { return error('${path}: missing task count') }
	maximum := snapshot.limit or { return error('${path}: missing task limit') }
	if current != expected || maximum != limit {
		return error('${path}: tasks and limit ${current}/${maximum}, expected ${expected}/${limit}')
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
	if global.current != none || global.limit != none {
		return error('global root unexpectedly displayed group tasks')
	}
	for name in ['pids.current', 'pids.max']! {
		source := sibling + '/' + name
		target := parent + '/' + name
		if C.mount(&char(source.str), &char(target.str), unsafe { nil }, u64(C.MS_BIND), unsafe { nil }) != 0 {
			return error('bind task control ${name}: errno ${last_error()}')
		}
		snapshot := activitygroupio.task_snapshot(directory, device, false, &data[0])
		if C.umount2(&char(target.str), 0) != 0 {
			return error('unmount task control ${name}: errno ${last_error()}')
		}
		if (name == 'pids.current' && (snapshot.current != none || snapshot.limit == none))
			|| (name == 'pids.max' && (snapshot.limit != none || snapshot.current == none)) {
			return error('accepted a substituted task control or lost the verified sibling: ${name}')
		}
	}
	report('HWTEST CASE task controls reject same-device binds and skip the global root PASS')
}
