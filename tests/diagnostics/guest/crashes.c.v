// SPDX-License-Identifier: GPL-2.0-or-later
module main

import json2
import strconv

#include <signal.h>
#include <sys/prctl.h>
#include <unistd.h>

struct ObservedCrash {
	pid           i32
	signal        i32
	accounting_id string
	uptime_ms     u64
	frames        []string
}

struct ObservedCrashes {
	version int
	crashes []ObservedCrash
}

// The child executes the fault in the same executable mapping as its parent,
// which can check that the reported instruction belongs to this exact site.
@[noinline]
fn crash_instruction() {
	$if arm64 {
		asm volatile arm64 { brk 0 }
	} $else {
		asm volatile amd64 { ud2 }
	}
}

fn crash_signal() int {
	return $if arm64 { C.SIGTRAP } $else { C.SIGILL }
}

fn reaped_crash(dumpable bool, synchronous bool) !int {
	pid := C.fork()
	if pid == 0 {
		if C.prctl(C.PR_SET_NAME, c'private-crash', 0, 0, 0) != 0
			|| C.prctl(C.PR_SET_DUMPABLE, int(dumpable), 0, 0, 0) != 0 {
			C._exit(101)
		}
		if synchronous {
			crash_instruction()
		} else {
			C.kill(C.getpid(), crash_signal())
		}
		C._exit(102)
	}
	mut status := 0
	if pid <= 0 || C.waitpid(pid, &status, 0) != pid || status != crash_signal() {
		return error('fixture did not die of the expected crash signal')
	}
	return pid
}

fn inspect_crashes(foreign int) !int {
	synchronous := reaped_crash(true, true)!
	private := reaped_crash(false, true)!
	asynchronous := reaped_crash(true, false)!
	result := run(program, ['crashes'])
	if result.exit_code != 0 { return error('retained crash report failed: ${result.output}') }
	if result.output.contains('private-crash') || result.output.contains('registers') || result.output.contains('arguments') {
		return error('private task fields reached the retained crash report')
	}
	view := json2.decode[ObservedCrashes](result.output)!
	if view.version != 1 || view.crashes.len != 1 {
		return error('unexpected retained crash count: ${view.crashes.len}')
	}
	crash := view.crashes[0]
	if crash.pid != synchronous || crash.pid in [private, asynchronous, foreign]
		|| crash.signal != crash_signal() || crash.accounting_id == '' || crash.frames.len !in 1 .. 17
		|| !crash.frames[0].starts_with('0x') {
		return error('retained stack did not match the eligible fault')
	}
	pc := strconv.parse_uint(crash.frames[0][2..], 16, 64)!
	site := u64(voidptr(crash_instruction))
	if pc < site || pc - site >= 32 { return error('reported instruction missed the faulting function') }
	failures := json2.decode[ObservedFailures](run(program, ['failures']).output)!
	mut found := false
	for failure in failures.failures {
		if failure.pid == synchronous {
			found = failure.accounting_id == crash.accounting_id && failure.uptime_ms == crash.uptime_ms
		}
	}
	if !found { return error('crash and exit summaries disagree on accounting identity') }
	invalid := run(program, ['crashes', '--system'])
	if invalid.exit_code == 0 || !invalid.output.contains('usage:') {
		return error('retained crashes accepted an unsupported argument')
	}
	return crash.frames.len
}
