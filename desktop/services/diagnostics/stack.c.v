// SPDX-License-Identifier: GPL-2.0-or-later
module main

import json2

#include <errno.h>
#include <unistd.h>

const task_stack_limit = 16

struct StackSample {
mut:
	status string = 'sampled'
	frames [task_stack_limit]u64
	count  int
}

struct StackReport {
	version int = 1
	pid     int
	tid     int
	status  string
	frames  []string
}

fn parse_frame(line string) !u64 {
	if line.len < 3 || line.len > 18 || !line.starts_with('0x') {
		return error('invalid task stack address')
	}
	mut address := u64(0)
	for at in 2 .. line.len {
		byte := line[at]
		digit := match byte {
			`0`...`9` { byte - `0` }
			`a`...`f` { byte - `a` + 10 }
			else { return error('invalid task stack address') }
		}
		address = (address << 4) | u64(digit)
	}
	if address == 0 { return error('invalid task stack address') }
	return address
}

fn parse_task_stack(bytes string) !StackSample {
	match bytes {
		'running\n' { return StackSample{ status: 'running' } }
		'unavailable\n' { return StackSample{ status: 'unavailable' } }
		else {}
	}
	mut sample := StackSample{}
	mut start := 0
	for end, byte in bytes {
		if byte != `\n` { continue }
		if sample.count == task_stack_limit { return error('task stack exceeds the frame limit') }
		sample.frames[sample.count] = parse_frame(unsafe { tos(bytes.str + start, end - start) })!
		sample.count++
		start = end + 1
	}
	if sample.count == 0 || start != bytes.len { return error('incomplete task stack sample') }
	return sample
}

fn task_stack_report(target TaskTarget, sample &StackSample) StackReport {
	mut frames := []string{cap: sample.count}
	for index in 0 .. sample.count { frames << '0x${sample.frames[index]:x}' }
	return StackReport{
		pid:    target.pid
		tid:    target.tid
		status: sample.status
		frames: frames
	}
}

fn (report StackReport) release() {
	for frame in report.frames { clear_task_bytes(frame.str, uint(frame.len)) }
	unsafe { report.frames.free() }
}

fn open_task_stack(target TaskTarget) !int {
	base := target.path()
	path := base + '/user_stack'
	defer {
		unsafe {
			base.free()
			path.free()
		}
	}
	return open_task_file(path, 'stack')
}

fn read_task_stack(fd int, target TaskTarget) !StackReport {
	// One read of the identity-pinned procfs file returns at most 16 lines.
	mut data := [task_stack_limit * 19 + 1]u8{}
	defer { clear_task_bytes(unsafe { &data[0] }, uint(data.len)) }
	count := C.diagnostics_pread(fd, unsafe { &data[0] }, uint(data.len), 0)
	if count < 0 { return task_read_error('stack', C.errno) }
	if count == 0 || count >= data.len { return error('task stack is unavailable or oversized') }
	mut sample := parse_task_stack(unsafe { tos(&data[0], count) })!
	defer { clear_task_bytes(unsafe { &u8(&sample.frames[0]) }, uint(sizeof(sample.frames))) }
	return task_stack_report(target, unsafe { &sample })
}

fn stack_report(args []string) !string {
	target := parse_task_target(args, 'stack')!
	fd := open_task_stack(target)!
	defer { C.close(fd) }
	report := read_task_stack(fd, target)!
	defer { report.release() }
	return json2.encode(report)
}
