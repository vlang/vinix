// SPDX-License-Identifier: GPL-2.0-or-later
module main

import json2

#include <pthread.h>
#include <signal.h>
#include <sys/prctl.h>
#include <sys/syscall.h>

struct C.pthread_t {}

fn C.pipe(&i32) int
fn C.kill(int, int) int
fn C.usleep(u32) int
fn C.prctl(int, ...) int
fn C.syscall(i64, ...) i64
fn C.pthread_create(&C.pthread_t, voidptr, fn (voidptr) voidptr, voidptr) int
fn C.pthread_join(C.pthread_t, voidptr) int

struct ObservedTask {
	version        int
	pid            int
	tid            int
	threads        int
	state          string
	syscall_number ?int
}

struct Reader {
	gate  int
	ready int
}

fn observed_wait(reader Reader) int {
	tid := i32(C.syscall(C.SYS_gettid))
	if C.write(reader.ready, &tid, sizeof(tid)) != sizeof(tid) { return -1 }
	mut value := u8(0)
	// Use fixed trailing syscall arguments to ensure that the raw registers
	// observable in procfs never make their way into the report.
	if C.syscall(C.SYS_read, i64(reader.gate), &value, u64(1), u64(0x1133557799bbddff),
		u64(0x31415161718191a1), u64(0x1246620042668246)) != 1 {
		return -1
	}
	return int(value)
}

fn observed_thread(context voidptr) voidptr {
	reader := unsafe { *(&Reader(context)) }
	if observed_wait(reader) != `x` { C._exit(2) }
	return unsafe { nil }
}

fn awaiting_tid(fd int) !int {
	mut tid := i32(0)
	if C.read(fd, &tid, sizeof(tid)) != sizeof(tid) || tid <= 0 {
		return error('worker failed to report its TID')
	}
	return int(tid)
}

fn release_wait(fd int, value u8) ! {
	byte := value
	if C.write(fd, &byte, 1) != 1 { return error('could not release worker') }
}

fn require_wait_report(executable string, pid int, tid int, threads int, args []string) ! {
	for _ in 0 .. 12 {
		result := run(executable, args)
		if result.exit_code != 0 { return error('task snapshot failed: ${result.output}') }
		if result.output.contains('0x') || result.output.contains('private-task') {
			return error('raw task data reached the snapshot')
		}
		view := json2.decode[ObservedTask](result.output)!
		if view.version != 1 || view.pid != pid || view.tid != tid || view.threads != threads {
			return error('snapshot returned the wrong task')
		}
		if view.state == 'sleeping' {
			number := view.syscall_number or { return error('sleeping worker has no syscall number') }
			if number == C.SYS_read { return }
			return error('snapshot returned the wrong waiting syscall')
		}
		C.usleep(1000)
	}
	return error('worker never reported a sleeping state')
}

fn check_denied(executable string, args []string) ! {
	result := run(executable, args)
	if result.exit_code != 1 || !result.output.contains('permission denied') || result.output.contains('"pid"') {
		return error('unauthorized snapshot was not rejected')
	}
}

fn inspect_own_process() ! {
	mut gate := [2]i32{}
	mut ready := [2]i32{}
	if C.pipe(&gate[0]) != 0 || C.pipe(&ready[0]) != 0 {
		return error('could not open worker pipes')
	}
	pid := C.fork()
	if pid == 0 {
		C.close(gate[1])
		C.close(ready[0])
		reader := Reader{gate[0], ready[1]}
		if C.prctl(C.PR_SET_NAME, c'private-task', 0, 0, 0) != 0 || observed_wait(reader) != `d`
			|| C.prctl(C.PR_SET_DUMPABLE, 0, 0, 0, 0) != 0 || observed_wait(reader) != `x` {
			C._exit(2)
		}
		C._exit(0)
	}
	C.close(gate[0])
	C.close(ready[1])
	defer {
		C.close(gate[1])
		C.close(ready[0])
	}
	if pid < 0 { return error('could not start task fixture') }
	mut status := 0
	mut reaped := false
	defer {
		if !reaped {
			C.kill(pid, C.SIGKILL)
			C.waitpid(pid, &status, 0)
		}
	}
	args := ['inspect', pid.str()]
	if awaiting_tid(ready[0])! != pid { return error('wrong worker PID') }
	require_wait_report('/usr/bin/vinix-admin', pid, pid, 1, ['diagnostics', ...args])!
	if C.kill(pid, C.SIGSTOP) != 0 || C.waitpid(pid, &status, C.WUNTRACED) != pid {
		return error('could not stop worker')
	}
	stopped := run(program, args)
	if stopped.exit_code != 0 || json2.decode[ObservedTask](stopped.output)!.state != 'stopped' {
		return error('snapshot missed a stopped worker')
	}
	if C.kill(pid, C.SIGCONT) != 0 { return error('could not resume worker') }
	release_wait(gate[1], `d`)!
	awaiting_tid(ready[0])!
	check_denied(program, args)!
	release_wait(gate[1], `x`)!
	reaped = C.waitpid(pid, &status, 0) == pid
	if !reaped || status != 0 { return error('worker exited unexpectedly') }
	gone := run(program, args)
	if gone.exit_code != 1 || gone.output.contains('"pid"') {
		return error('exited task produced a snapshot')
	}
}

fn inspect_own_thread() ! {
	mut gate := [2]i32{}
	mut ready := [2]i32{}
	if C.pipe(&gate[0]) != 0 || C.pipe(&ready[0]) != 0 {
		return error('could not open thread pipes')
	}
	mut worker := C.pthread_t{}
	reader := Reader{gate[0], ready[1]}
	if C.pthread_create(&worker, unsafe { nil }, observed_thread, unsafe { &reader }) != 0 {
		return error('could not start task thread')
	}
	defer {
		byte := u8(`x`)
		C.write(gate[1], &byte, 1)
		C.pthread_join(worker, unsafe { nil })
		for fd in [gate[0], gate[1], ready[0], ready[1]]! { C.close(fd) }
	}
	pid := int(C.getpid())
	tid := awaiting_tid(ready[0])!
	if tid == pid { return error('worker has no separate task identity') }
	require_wait_report(program, pid, tid, 2, ['inspect', pid.str(), '--thread', tid.str()])!
}

fn ordinary_process_inspection() ! {
	if C.setgid(1000) != 0 || C.setuid(1000) != 0 || C.getuid() != 1000
		|| C.prctl(C.PR_SET_DUMPABLE, 1, 0, 0, 0) != 0 {
		return error('could not prepare an ordinary inspection account')
	}
	admin := '/usr/bin/vinix-admin'
	help := run(admin, ['help', 'diagnostics'])
	if help.exit_code != 0 || !help.output.contains('diagnostics inspect PID') {
		return error('administrative help does not list task inspection')
	}
	check_denied(admin, ['diagnostics', 'inspect', '1'])!
	inspect_own_process()!
	inspect_own_thread()!
	invalid := run(program, ['inspect', '1/../2'])
	if invalid.exit_code != 1 || !invalid.output.contains('positive 32-bit integers') {
		return error('invalid PID was not rejected')
	}
}

fn test_process_guest() ! {
	pid := C.fork()
	if pid == 0 {
		ordinary_process_inspection() or {
			report(err.msg())
			C._exit(1)
			return
		}
		C._exit(0)
	}
	mut status := 0
	if pid < 0 || C.waitpid(pid, &status, 0) != pid || status != 0 {
		return error('ordinary task inspection checks failed')
	}
}
