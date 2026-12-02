// SPDX-License-Identifier: GPL-2.0-or-later
module main

import json2
import os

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

struct ObservedSignalCount {
	signal int @[required]
	count  int @[required]
}

struct ObservedFailureSummary {
	version       int @[required]
	nonzero_exits int @[required]
	signal_deaths []ObservedSignalCount @[required]
}

fn failure_summary(result os.Result) !ObservedFailureSummary {
	if result.exit_code != 0 { return error('retained failure export failed: ${result.output}') }
	summary := json2.decode[ObservedFailureSummary](result.output, strict: true)!
	if summary.version != 1 { return error('unexpected failure export version') }
	return summary
}

fn (summary ObservedFailureSummary) deaths(signal int) int {
	for entry in summary.signal_deaths {
		if entry.signal == signal { return entry.count }
	}
	return 0
}

fn (summary ObservedFailureSummary) total_deaths() int {
	mut count := 0
	for entry in summary.signal_deaths { count += entry.count }
	return count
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
	before := failure_summary(run(program, ['export-failures']))!
	ok := reaped_exit(0, true)!
	private := reaped_exit(23, false)!
	failed := reaped_exit(17, true)!
	C.usleep(20_000)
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
	after := failure_summary(run('/usr/bin/vinix-admin', ['diagnostics', 'export-failures']))!
	if after.nonzero_exits != before.nonzero_exits + 1 || after.total_deaths() != before.total_deaths() + 1
		|| after.deaths(C.SIGKILL) != before.deaths(C.SIGKILL) + 1 {
		return error('failure export did not count exactly the two accessible failures')
	}
	bound := view.failures[0].uptime_ms.str()
	filtered := failure_summary(run(program, ['export-failures', '--uptime-from-ms', bound, '--uptime-to-ms', bound]))!
	if filtered.nonzero_exits != 0 || filtered.signal_deaths != [ObservedSignalCount{signal: C.SIGKILL, count: 1}] {
		return error('failure export did not isolate the accessible signal at an inclusive uptime bound')
	}
	for invalid in [run(program, ['export-failures', '--system']),
		run('/usr/bin/vinix-admin', ['diagnostics', 'export-failures', '--system'])] {
		if invalid.exit_code == 0 || !invalid.output.contains('usage:') {
			return error('retained failure export accepted a scope override')
		}
	}
	for invalid in [run(program, ['failures', '--system']), run('/usr/bin/vinix-admin', ['diagnostics', 'failures', '1'])] {
		if invalid.exit_code == 0 || !invalid.output.contains('usage:') {
			return error('retained failures accepted an unsupported argument')
		}
	}
}
