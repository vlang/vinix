// SPDX-License-Identifier: GPL-2.0-or-later
module activitygroupio

import desktop.activityhistory

pub const unlimited_tasks = i64(-1)

pub struct TaskSnapshot {
pub:
	current ?u64
	limit   ?i64
}

fn task_number(data string) ?u64 {
	if data.len < 2 || data[0] < `0` || data[0] > `9` { return none }
	value, end := activityhistory.number(data, 0)?
	if end != data.len - 1 || data[end] != `\n` { return none }
	return value
}

fn task_limit(data string) ?i64 {
	if data == 'max\n' { return unlimited_tasks }
	value := task_number(data)?
	if value > u64(max_i64) { return none }
	return i64(value)
}

pub fn task_snapshot(directory int, device u64, root_path bool, buffer &u8) TaskSnapshot {
	maximum := verified_control_text(directory, c'pids.max', device, buffer, 32)
	if root_path && maximum == none {
		// The global root has no pids.max. Its pids.current scans the entire
		// process table with the PID lock held, so leave it out of the view.
		return TaskSnapshot{}
	}
	limit := if data := maximum { task_limit(data) } else { none }
	current := verified_control_text(directory, c'pids.current', device, buffer, 32)
	return TaskSnapshot{
		current: if data := current { task_number(data) } else { none }
		limit: limit
	}
}
