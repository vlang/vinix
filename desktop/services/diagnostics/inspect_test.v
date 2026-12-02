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

fn test_observation_requires_a_bounded_integral_duration() ! {
	leader, first := parse_observation(['14', '1'])!
	assert leader.pid == 14 && leader.tid == 14 && first == 1
	thread, last := parse_observation(['14', '--thread', '15', '30'])!
	assert thread.path() == '/proc/14/task/15' && last == 30
	for args in [['14'], ['14', '0'], ['14', '-1'], ['14', '31'], ['14', '1.5'],
		['14', '--thread', '15'], ['14', '--thread', '0', '1']] {
		if _, _ := parse_observation(args) { return error('accepted invalid observation arguments') }
	}
}

fn test_task_stack_report_preserves_order_and_exact_addresses() ! {
	target := parse_task_target(['14', '--thread', '15'], 'stack')!
	assert target.path() == '/proc/14/task/15'
	sample := parse_task_stack('0x1234\n0xfedcba9876543210\n')!
	line := encode_stack_report(target, &sample)
	report := json2.decode[StackReport](line)!
	assert report.version == 1
	assert report.pid == 14
	assert report.tid == 15
	assert report.status == 'sampled'
	assert report.frames == ['0x1234', '0xfedcba9876543210']
	for status in ['running', 'unavailable'] {
		empty := parse_task_stack('${status}\n')!
		without_frames := json2.decode[StackReport](encode_stack_report(target, &empty))!
		assert without_frames.status == status
		assert without_frames.frames.len == 0
	}
}

fn test_task_stack_rejects_invalid_or_extra_data() ! {
	assert parse_task_stack('0xffffffffffffffff\n'.repeat(task_stack_limit))!.count == task_stack_limit
	for bad in ['', '0x1', '0x1\nextra', '0x0\n', '0xg\n', '0x10000000000000000\n', 'running\n0x1\n',
		'0x1\n'.repeat(task_stack_limit + 1)] {
		parse_task_stack(bad) or { continue }
		return error('accepted an invalid stack sample')
	}
}
