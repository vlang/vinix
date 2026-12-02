// SPDX-License-Identifier: GPL-2.0-or-later
module main

import os
import time

#include <errno.h>
#include <fcntl.h>
#include <string.h>
#include <unistd.h>

@[c: 'pread']
fn C.diagnostics_pread(int, voidptr, uint, i64) int

$if macos {
	@[c: 'memset_s']
	fn C.diagnostics_clear(voidptr, uint, int, uint) int
} $else {
	@[c: 'explicit_bzero']
	fn C.diagnostics_clear(voidptr, uint)
}

struct TaskStatus {
mut:
	pid     int
	tid     int
	threads int
	state   string
}

struct TaskSnapshot {
	version        int = 1
	pid            int
	tid            int
	threads        int
	state          string
	syscall_number ?int
}

struct TaskTarget {
	pid      int
	tid      int
	threaded bool
}

struct TaskReader {
	target      TaskTarget
	status_path string
	syscall_fd  int
}

struct TaskObservation {
	version int = 1
mut:
	samples []TimedTaskSnapshot
}

struct TimedTaskSnapshot {
	elapsed_ms i64
	task       TaskSnapshot
	stack      ?StackReport
}

fn parse_task_target(args []string, command string) !TaskTarget {
	if args.len != 1 && !(args.len == 3 && args[1] == '--thread') {
		return error('usage: vinix-diagnostics ${command} PID [--thread TID]')
	}
	pid := positive_id(args[0])!
	return TaskTarget{
		pid:      pid
		tid:      if args.len == 3 { positive_id(args[2])! } else { pid }
		threaded: args.len == 3
	}
}

fn (target TaskTarget) path() string {
	return if target.threaded {
		'/proc/${target.pid}/task/${target.tid}'
	} else {
		'/proc/${target.pid}'
	}
}

fn decimal(value string) ?int {
	if value.len == 0 || value.len > 10 { return none }
	mut parsed := u64(0)
	for byte in value {
		if byte < `0` || byte > `9` { return none }
		parsed = parsed * 10 + u64(byte - `0`)
	}
	if parsed > 2147483647 { return none }
	return int(parsed)
}

fn positive_id(value string) !int {
	id := decimal(value) or { return error('PID and TID must be positive 32-bit integers') }
	if id == 0 { return error('PID and TID must be positive 32-bit integers') }
	return id
}

// The borrowed line views live only as long as the read buffer. Keep just
// the numeric fields and static state names, even on malformed input.
fn parse_task_status(bytes string) !TaskStatus {
	mut status := TaskStatus{}
	mut start := 0
	for end, byte in bytes {
		if byte != `\n` { continue }
		line := unsafe { tos(&bytes[start], end - start) }
		start = end + 1
		if line.starts_with('Tgid:\t') && status.pid == 0 {
			status.pid = positive_id(unsafe { tos(line.str + 6, line.len - 6) })!
		} else if line.starts_with('Pid:\t') && status.tid == 0 {
			status.tid = positive_id(unsafe { tos(line.str + 5, line.len - 5) })!
		} else if line.starts_with('Threads:\t') && status.threads == 0 {
			status.threads = positive_id(unsafe { tos(line.str + 9, line.len - 9) })!
		} else if line.starts_with('State:\t') && status.state == '' {
			status.state = match line {
				'State:\tR (running)' { 'running' }
				'State:\tS (sleeping)' { 'sleeping' }
				'State:\tT (stopped)' { 'stopped' }
				'State:\tZ (zombie)' { 'zombie' }
				else { return error('invalid task scheduling state') }
			}
		}
	}
	if start != bytes.len || status.pid == 0 || status.tid == 0 || status.threads == 0 || status.state == '' {
		return error('incomplete task status')
	}
	return status
}

fn parse_task_syscall(line string) !int {
	if line == 'running\n' { return -1 }
	if line.len == 0 || line[line.len - 1] != `\n` {
		return error('incomplete task syscall sample')
	}
	for end, byte in line {
		if byte == ` ` {
			return decimal(unsafe { tos(line.str, end) }) or { return error('invalid task syscall number') }
		}
	}
	return error('invalid task syscall sample')
}

fn clear_task_bytes(data &u8, len uint) {
	$if macos {
		C.diagnostics_clear(data, len, 0, len)
	} $else {
		C.diagnostics_clear(data, len)
	}
}

fn release_task_bytes(data &u8, len uint) {
	clear_task_bytes(data, len)
	unsafe { free(data) }
}

fn task_read_error(source string, code int) IError {
	return match code {
		C.EACCES, C.EPERM { error('permission denied for task inspection') }
		C.ESRCH { error('task exited or changed during inspection') }
		C.ENOENT { error('task unavailable or kernel inspection is unsupported') }
		else { error('cannot read task ${source}: ${os.posix_get_error_msg(code)}') }
	}
}

fn open_task_file(path string, source string) !int {
	fd := C.open(&char(path.str), C.O_RDONLY | C.O_CLOEXEC | C.O_NOFOLLOW | C.O_NONBLOCK, 0)
	if fd < 0 { return task_read_error(source, C.errno) }
	return fd
}

fn task_status(path string) !TaskStatus {
	fd := open_task_file(path, 'status')!
	defer { C.close(fd) }
	capacity := 2048
	data := unsafe { malloc(capacity) }
	defer { release_task_bytes(data, uint(capacity)) }
	count := C.diagnostics_pread(fd, data, capacity, 0)
	if count < 0 { return task_read_error('status', C.errno) }
	if count == 0 || count >= capacity { return error('task status is unavailable or oversized') }
	return parse_task_status(unsafe { tos(data, count) })
}

fn open_task_reader(target TaskTarget) !TaskReader {
	base := target.path()
	syscall_path := base + '/syscall'
	defer {
		unsafe {
			base.free()
			syscall_path.free()
		}
	}
	// Opening syscall pins the kernel's inspection identity for this task.
	fd := open_task_file(syscall_path, 'syscall')!
	return TaskReader{ target: target, status_path: base + '/status', syscall_fd: fd }
}

fn (reader TaskReader) close() {
	C.close(reader.syscall_fd)
	unsafe { reader.status_path.free() }
}

fn (reader TaskReader) snapshot() !TaskSnapshot {
	// The pinned read checks permission and rejects a task replaced by
	// exit, reuse, or exec after status was read by name.
	status := task_status(reader.status_path)!
	capacity := 256
	data := unsafe { malloc(capacity) }
	defer { release_task_bytes(data, uint(capacity)) }
	count := C.diagnostics_pread(reader.syscall_fd, data, capacity, 0)
	if count < 0 { return task_read_error('syscall', C.errno) }
	if count == 0 || count >= capacity || status.pid != reader.target.pid
		|| status.tid != reader.target.tid {
		return error('task changed during inspection')
	}
	number := parse_task_syscall(unsafe { tos(data, count) })!
	return TaskSnapshot{
		pid:            reader.target.pid
		tid:            reader.target.tid
		threads:        status.threads
		state:          status.state
		syscall_number: if number >= 0 { ?int(number) } else { none }
	}
}

fn inspect(args []string) !TaskSnapshot {
	reader := open_task_reader(parse_task_target(args, 'inspect')!)!
	defer { reader.close() }
	return reader.snapshot()
}

const observe_usage = 'usage: vinix-diagnostics observe PID [--thread TID] SECONDS [--stack]'

fn parse_observation(args []string) !(TaskTarget, int, bool) {
	with_stack := args.len > 0 && args.last() == '--stack'
	operands := if with_stack { args[..args.len - 1] } else { args }
	if operands.len != 2 && !(operands.len == 4 && operands[1] == '--thread') {
		return error(observe_usage)
	}
	seconds := decimal(operands.last()) or { return error('observation duration must be 1 to 30 seconds') }
	if seconds < 1 || seconds > 30 {
		return error('observation duration must be 1 to 30 seconds')
	}
	return parse_task_target(operands[..operands.len - 1], 'observe')!, seconds, with_stack
}

fn (observation TaskObservation) release() {
	for sample in observation.samples {
		if report := sample.stack { report.release() }
	}
	unsafe { observation.samples.free() }
}

fn observe(args []string) !TaskObservation {
	target, seconds, with_stack := parse_observation(args)!
	reader := open_task_reader(target)!
	defer { reader.close() }
	stack_fd := if with_stack { open_task_stack(target)! } else { -1 }
	defer { if stack_fd >= 0 { C.close(stack_fd) } }
	started := time.sys_mono_now()
	mut observation := TaskObservation{samples: []TimedTaskSnapshot{cap: seconds + 1}}
	mut complete := false
	defer { if !complete { observation.release() } }
	for step in 0 .. seconds + 1 {
		if step > 0 { time.sleep(time.second) }
		task := reader.snapshot()!
		stack := if with_stack { ?StackReport(read_task_stack(stack_fd, target)!) } else { none }
		observation.samples << TimedTaskSnapshot{
			elapsed_ms: (time.sys_mono_now() - started) / time.millisecond
			task:       task
			stack:      stack
		}
	}
	complete = true
	return observation
}
