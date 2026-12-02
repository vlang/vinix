// SPDX-License-Identifier: GPL-2.0-or-later
module main

import json2
import os
import strconv

#include <signal.h>
#include <sys/prctl.h>
#include <sys/syscall.h>
#include <unistd.h>

const seccomp_kill_process = u32(0x80000000)

struct SockFilter {
	code u16
	jt   u8
	jf   u8
	k    u32
}

struct SockFprog {
	len    u16
	filter &SockFilter
}

// The parent can examine the exact instruction reported for this child.
@[noinline]
fn denied_getpid() {
	$if arm64 {
		asm volatile arm64 {
			mov x8, 172
			svc 0
			; ; ; x0
			      x8
			      memory
		}
	} $else {
		asm volatile amd64 {
			mov eax, 39
			syscall
			; ; ; rax
			      rcx
			      r11
			      memory
		}
	}
}

fn reaped_sigsys(dumpable bool, filter_action ?u32) !int {
	pid := C.fork()
	if pid == 0 {
		if C.prctl(C.PR_SET_DUMPABLE, int(dumpable), 0, 0, 0) != 0 { C._exit(101) }
		if action := filter_action {
			filters := [SockFilter{ code: 0x20 }, SockFilter{ code: 0x15, jf: 1, k: u32(C.SYS_getpid) },
				SockFilter{ code: 0x06, k: action }, SockFilter{ code: 0x06, k: 0x7fff0000 }]!
			program_filter := SockFprog{ len: filters.len, filter: unsafe { &filters[0] } }
			if C.prctl(C.PR_SET_NO_NEW_PRIVS, 1, 0, 0, 0) != 0
				|| C.prctl(C.PR_SET_SECCOMP, 2, &program_filter, 0, 0) != 0 {
				C._exit(102)
			}
			denied_getpid()
		} else {
			C.kill(C.getpid(), C.SIGSYS)
		}
		C._exit(103)
	}
	mut status := 0
	if pid <= 0 || C.waitpid(pid, &status, 0) != pid || status != C.SIGSYS {
		return error('fixture did not die of SIGSYS, wait status ${status}')
	}
	return pid
}

fn require_policy_stack(result os.Result, pid int) !ObservedCrash {
	if result.exit_code != 0 { return error('retained SIGSYS lookup failed: ${result.output}') }
	view := json2.decode[ObservedCrashes](result.output)!
	if view.version != 1 || view.crashes.len != 1 {
		return error('expected exactly one visible crash stack, found ${view.crashes.len}')
	}
	crash := view.crashes[0]
	if crash.pid != pid || crash.signal != C.SIGSYS || crash.frames.len !in 1 .. 17
		|| !crash.frames[0].starts_with('0x') {
		return error('wrong process or signal in the SIGSYS crash stack')
	}
	pc := strconv.parse_uint(crash.frames[0][2..], 16, 64)!
	site := u64(voidptr(denied_getpid))
	if pc < site || pc - site >= 32 {
		return error('SIGSYS stack missed the rejected syscall function')
	}
	$if arm64 {
		if pc & 3 != 0 || unsafe { *&u32(pc) } != 0xd4000001 {
			return error('initial address was not the rejected SVC instruction')
		}
	} $else {
		if unsafe { *&u8(pc) } != 0x0f || unsafe { *&u8(pc + 1) } != 0x05 {
			return error('initial address was not the rejected SYSCALL instruction')
		}
	}
	return crash
}

fn ordinary_policy_crash() ! {
	if C.setgid(1000) != 0 || C.setuid(1000) != 0 || C.getuid() != 1000 {
		return error('could not prepare an ordinary account')
	}
	os.setenv('HOME', private_home, true)
	require_crash_export(run(program, ['export-crashes']), 0)!
	before := run(program, ['export'])
	if before.exit_code != 0 { return error('could not read initial aggregate journal') }
	pid := reaped_sigsys(true, seccomp_kill_process)!
	reaped_sigsys(false, seccomp_kill_process)!
	reaped_sigsys(true, u32(0))! // KILL_THREAD
	reaped_sigsys(true, none)!
	crash := require_policy_stack(run('/usr/bin/vinix-admin', ['diagnostics', 'crashes']), pid)!
	require_crash_export(run('/usr/bin/vinix-admin', ['diagnostics', 'export-crashes']), C.SIGSYS)!
	result := run(program, ['failures'])
	if result.exit_code != 0 { return error('retained failure lookup failed: ${result.output}') }
	view := json2.decode[ObservedFailures](result.output)!
	if !view.failures.any(it.pid == crash.pid && it.signal == ?int(C.SIGSYS)
		&& it.accounting_id == crash.accounting_id && it.uptime_ms == crash.uptime_ms) {
		return error('SIGSYS stack and retained exit identity differ')
	}
	if before != run(program, ['export']) {
		return error('SIGSYS stacks changed the aggregate journal')
	}
}

fn test_syscall_policy_crash() ! {
	os.chown(private_home, 1000, 1000)!
	foreign := reaped_sigsys(true, seccomp_kill_process)!
	reaped_sigsys(false, seccomp_kill_process)!
	require_policy_stack(run(program, ['crashes']), foreign)!
	require_crash_export(run(program, ['export-crashes']), C.SIGSYS)!
	pid := C.fork()
	if pid == 0 {
		ordinary_policy_crash() or {
			report(err.msg())
			C._exit(1)
		}
		C._exit(0)
	}
	mut status := 0
	if pid <= 0 || C.waitpid(pid, &status, 0) != pid || status != 0 {
		return error('ordinary-account SIGSYS inspection failed')
	}
	report('HWTEST SYSCALL POLICY CRASH PASS exact instruction, exit identity, dumpability, foreign UID and aggregate privacy')
	report('HWTEST SYSCALL POLICY CRASH EXPORT PASS counts only eligible process kills')
}
