// SPDX-License-Identifier: GPL-2.0-or-later
module main

import json2

fn test_task_state_uses_only_named_numeric_fields() ! {
	for indicator, expected in {
		'R (running)':  'running'
		'S (sleeping)': 'sleeping'
		'T (stopped)':  'stopped'
	} {
		status := parse_task_status('Name:\tprivate-task\nState:\t${indicator}\nTgid:\t14\nPid:\t15\nThreads:\t3\n')!
		assert status == TaskStatus{14, 15, 3, expected}
	}
	for damaged in ['Tgid:\t14\nPid:\t15\nThreads:\t3\n',
		'State:\tS (sleeping)\nTgid:\t14\nPid:\t15\nThreads:\t3'] {
		parse_task_status(damaged) or { continue }
		return error('accepted incomplete status')
	}
}

fn test_task_syscall_returns_only_published_call_number() ! {
	assert parse_task_syscall('running\n')! == -1
	assert parse_task_syscall('0 0x2 0x555555555555 0xff 0xffff 0x0 0x0 0x123456 0xaaffffff\n')! == 0
	for invalid in ['0 0x2', '4294967296 0x0\n', 'sys_read 0x0\n'] {
		parse_task_syscall(invalid) or { continue }
		return error('accepted malformed sample')
	}
	with_call := json2.encode(TaskSnapshot{ pid: 7, tid: 8, threads: 2, state: 'sleeping', syscall_number: 0 })
	assert with_call.contains('"syscall_number":0')
	without_call := json2.encode(TaskSnapshot{ pid: 7, tid: 8, threads: 2, state: 'running' })
	assert !without_call.contains('syscall_number')
}
