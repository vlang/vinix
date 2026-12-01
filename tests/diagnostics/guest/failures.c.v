// SPDX-License-Identifier: GPL-2.0-or-later
module main

import json2

#include <signal.h>
#include <sys/prctl.h>
#include <unistd.h>

fn C.pause() int

struct ObservedFailure {
	pid           i32
	accounting_id string
	uptime_ms     u64
	signal        ?int
	exit_code     ?int
}

struct ObservedFailures {
	version  int
	failures []ObservedFailure
}

fn reaped_exit(code int, dumpable bool) !int {
	pid := C.fork()
	if pid == 0 {
		if C.prctl(C.PR_SET_NAME, c'private-exit', 0, 0, 0) != 0
			|| C.prctl(C.PR_SET_DUMPABLE, int(dumpable), 0, 0, 0) != 0 {
			C._exit(101)
		}
		C._exit(code)
	}
	mut status := 0
	if pid <= 0 || C.waitpid(pid, &status, 0) != pid || status != code << 8 {
		return error('failed to observe fixture exit')
	}
	return pid
}

fn reaped_signal() !int {
	pid := C.fork()
	if pid == 0 {
		for { C.pause() }
	}
	mut status := 0
	if pid <= 0 || C.kill(pid, C.SIGKILL) != 0 || C.waitpid(pid, &status, 0) != pid
		|| status != C.SIGKILL {
		return error('failed to observe fixture signal')
	}
	return pid
}

fn inspect_failures(foreign int) ! {
	ok := reaped_exit(0, true)!
	private := reaped_exit(23, false)!
	failed := reaped_exit(17, true)!
	signaled := reaped_signal()!
	result := run('/usr/bin/vinix-admin', ['diagnostics', 'failures'])
	if result.exit_code != 0 { return error('retained failure report failed: ${result.output}') }
	if result.output.contains('private-exit') || result.output.contains('cpu_ns') || result.output.contains('arguments') {
		return error('private task fields reached the retained failure report')
	}
	view := json2.decode[ObservedFailures](result.output)!
	if view.version != 1 || view.failures.len < 2 || view.failures.len > 256
		|| view.failures[0].pid != signaled || view.failures[0].signal != ?int(C.SIGKILL)
		|| view.failures[1].pid != failed || view.failures[1].exit_code != ?int(17)
		|| view.failures[0].accounting_id == '' || view.failures[1].accounting_id == ''
		|| view.failures[0].accounting_id == view.failures[1].accounting_id
		|| view.failures[0].uptime_ms < view.failures[1].uptime_ms {
		return error('retained reports did not match the ordinary account failures')
	}
	for failure in view.failures {
		if failure.pid in [ok, private, foreign] { return error('retained report exposed an ineligible exit') }
	}
	for invalid in [run(program, ['failures', '--system']), run('/usr/bin/vinix-admin', ['diagnostics', 'failures', '1'])] {
		if invalid.exit_code == 0 || !invalid.output.contains('usage:') {
			return error('retained failures accepted an unsupported argument')
		}
	}
}
