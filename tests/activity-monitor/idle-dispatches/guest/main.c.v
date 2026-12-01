// SPDX-License-Identifier: GPL-2.0-or-later
module main

import os
import time

#include <fcntl.h>
#include <sched.h>
#include <signal.h>
#include <sys/reboot.h>
#include <sys/wait.h>
#include <unistd.h>

fn C.reboot(int) int
fn C.sched_yield() int
fn C.setgid(u32) int
fn C.setuid(u32) int
fn C.kill(int, int) int
fn C.waitpid(int, &int, int) int

const serial_device = $if arm64 { c'/dev/console' } $else { c'/dev/com1' }
const ready = '/tmp/runnable-child'

fn report(line string) {
	fd := C.open(serial_device, C.O_WRONLY | C.O_CLOEXEC, 0)
	text := line + '\n'
	C.write(if fd >= 0 { fd } else { 1 }, text.str, u32(text.len))
	if fd >= 0 { C.close(fd) }
}

fn counter(text string, field string) !u64 {
	prefix := field + ': '
	for line in text.split_into_lines() {
		if !line.starts_with(prefix) { continue }
		value := line[prefix.len..]
		if value.len == 0 || !value.bytes().all(it >= `0` && it <= `9`) {
			return error('nondecimal ${field}')
		}
		return value.u64()
	}
	return error('missing ${field}')
}

fn sample() !u64 {
	return counter(os.read_file('/proc/self/io')!, 'idle_dispatches')
}

fn check_dispatches() ! {
	stat := os.read_file('/proc/stat')!
	if !stat.contains('\ncpu0 ') || stat.contains('\ncpu1 ') {
		return error('the fixture requires one online CPU')
	}
	before := os.read_file('/proc/self/io')!
	idle := counter(before, 'idle_dispatches')!
	wakeups := counter(before, 'event_wakeups')!
	for _ in 0 .. 16 {
		time.sleep(20 * time.millisecond)
	}
	after := os.read_file('/proc/self/io')!
	slept := counter(after, 'idle_dispatches')!
	woke := counter(after, 'event_wakeups')!
	if slept < idle + 8 || woke < wakeups + 8 {
		return error('idle ${idle} -> ${slept}, event ${wakeups} -> ${woke}')
	}
	report('HWTEST INFO idle dispatches +${slept - idle} and event wakeups +${woke - wakeups} after 16 sleeps')
}

fn runnable_child() {
	own := sample() or { exit(1) }
	// The parent's sleep count must not follow the child across fork.
	if own > 1 { exit(1) }
	os.write_file(ready, 'ready') or { exit(1) }
	for {
		C.sched_yield()
	}
}

fn check_runnable_handoffs() ! {
	pid := C.fork()
	if pid < 0 { return error('fork failed') }
	if pid == 0 {
		runnable_child()
		exit(1)
	}
	defer {
		C.kill(pid, C.SIGKILL)
		mut status := 0
		C.waitpid(pid, &status, 0)
	}
	for _ in 0 .. 128 {
		if os.exists(ready) { break }
		C.sched_yield()
	}
	if !os.exists(ready) {
		return error('runnable child did not start with fresh accounting')
	}
	before := sample()!
	for _ in 0 .. 128 {
		if C.sched_yield() != 0 { return error('sched_yield failed') }
	}
	after := sample()!
	if before != after { return error('ordinary handoffs changed idle dispatches ${before} -> ${after}') }
	report('HWTEST INFO 128 runnable-process handoffs left idle dispatches unchanged')
}

fn check_privacy() ! {
	pid := C.fork()
	if pid < 0 { return error('could not fork ordinary reader') }
	if pid == 0 {
		if C.setgid(1000) != 0 || C.setuid(1000) != 0 { exit(1) }
		sample() or { exit(1) }
		root_io := os.read_file('/proc/1/io') or { '' }
		exit(if root_io.contains('idle_dispatches:') { 1 } else { 0 })
	}
	mut status := 0
	if C.waitpid(pid, &status, 0) != pid || status != 0 {
		return error('ordinary reader visibility check failed')
	}
	report('HWTEST INFO ordinary account could read its own counter only')
}

fn main() {
	report('HWTEST START idle-dispatches')
	run() or {
		report('HWTEST FAIL idle-dispatches: ${err}')
		C.reboot(C.RB_POWER_OFF)
		exit(1)
	}
	report('HWTEST PASS idle-dispatches')
	C.reboot(C.RB_POWER_OFF)
}

fn run() ! {
	check_dispatches()!
	check_runnable_handoffs()!
	check_privacy()!
}
