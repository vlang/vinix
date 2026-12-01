// SPDX-License-Identifier: GPL-2.0-or-later
module main

import os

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

fn inspect(args []string) !TaskSnapshot {
	target := parse_task_target(args, 'inspect')!
	base := target.path()
	status_path := base + '/status'
	syscall_path := base + '/syscall'
	defer {
		unsafe {
			base.free()
			status_path.free()
			syscall_path.free()
		}
	}
	// Opening syscall pins the kernel's inspection identity for this task.
	// Sample status afterwards, then read the pinned descriptor. That read
	// checks permission and rejects a task replaced by exit, reuse or exec.
	fd := open_task_file(syscall_path, 'syscall')!
	defer { C.close(fd) }
	status := task_status(status_path)!
	capacity := 256
	data := unsafe { malloc(capacity) }
	defer { release_task_bytes(data, uint(capacity)) }
	count := C.diagnostics_pread(fd, data, capacity, 0)
	if count < 0 { return task_read_error('syscall', C.errno) }
	if count == 0 || count >= capacity || status.pid != target.pid || status.tid != target.tid {
		return error('task changed during inspection')
	}
	number := parse_task_syscall(unsafe { tos(data, count) })!
	return TaskSnapshot{
		pid:            target.pid
		tid:            target.tid
		threads:        status.threads
		state:          status.state
		syscall_number: if number >= 0 { ?int(number) } else { none }
	}
}
