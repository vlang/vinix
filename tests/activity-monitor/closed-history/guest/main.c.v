// SPDX-License-Identifier: GPL-2.0-or-later
module main

import desktop.activityhistory
import desktop.sessionipc
import os
import time

#include <fcntl.h>
#include <signal.h>
#include <sys/reboot.h>
#include <sys/wait.h>
#include <unistd.h>

fn C.reboot(int) int
fn C.waitpid(int, &int, int) int
fn C.setgid(u32) int
fn C.setuid(u32) int
fn C.kill(int, int) int

const home = '/home/ordinary'
const serial_device = $if arm64 { c'/dev/console' } $else { c'/dev/com1' }

fn report(line string) {
	fd := C.open(serial_device, C.O_WRONLY | C.O_CLOEXEC, 0)
	text := line + '\n'
	C.write(if fd >= 0 { fd } else { 1 }, text.str, u32(text.len))
	if fd >= 0 { C.close(fd) }
}

fn wait_poll(description string, timeout_ms i64, ready fn () bool) ! {
	deadline := sessionipc.monotonic_millis() + timeout_ms
	for sessionipc.monotonic_millis() < deadline {
		if ready() { return }
		time.sleep(100 * time.millisecond)
	}
	return error('timed out waiting for ${description}')
}

fn test_history() ! {
	if C.setgid(1000) != 0 || C.setuid(1000) != 0 || C.getuid() != 1000 {
		return error('could not enter ordinary account')
	}
	os.setenv('VINIX_SESSION_RUNTIME', home, true)
	home_fd := activityhistory.open_home(home)
	if home_fd < 0 { return error('could not open user home') }
	defer { C.close(home_fd) }
	pid := sessionipc.session_start_broker(home) or { return error('could not start the actual broker') }
	mut stopped := false
	defer {
		sessionipc.session_close_control()
		if !stopped {
			C.kill(pid, C.SIGKILL)
			mut status := 0
			C.waitpid(pid, &status, 0)
		}
	}
	wait_poll('broker readiness', 4000, fn () bool {
		return sessionipc.session_call_ok('ping', [])
	})!
	if os.exists(home + '/' + activityhistory.directory_name) {
		return error('broker wrote an archive without opt-in')
	}
	// The same private archive state as Activity Monitor's Keep History action.
	mut archive := activityhistory.Archive{}
	if archive.acquire(home_fd, true) != .locked { return error('could not opt in to history') }
	if !archive.publish(activityhistory.magic.bytes(), false) {
		return error('could not create history')
	}
	archive.close()
	wait_poll('two background checkpoints with live CPU and memory', 36_000, fn [home_fd] () bool {
		mut probe := activityhistory.Archive{}
		if probe.acquire(home_fd, false) != .locked { return false }
		defer { probe.close() }
		record, state := probe.read()
		return state == .loaded && record.count == 2 && record.points[0].valid & 3 == 2
			&& record.points[1].valid & 3 == 3 && record.points[1].wall_ms - record.points[0].wall_ms >= 14_000
	})!
	sessionipc.session_close_control()
	mut status := 0
	for _ in 0 .. 50 {
		if C.waitpid(pid, &status, C.WNOHANG) == pid {
			stopped = true
			if status != 0 { return error('broker failed during shutdown') }
			return
		}
		time.sleep(100 * time.millisecond)
	}
	return error('broker did not stop after session control closed')
}

fn run_guest() ! {
	os.chown(home, 1000, 1000)!
	pid := C.fork()
	if pid == 0 {
		test_history() or {
			report('ordinary session check failed: ${err.msg()}')
			C._exit(1)
			return
		}
		C._exit(0)
	}
	mut status := 0
	if pid < 0 || C.waitpid(pid, &status, 0) != pid || status != 0 {
		return error('ordinary history check failed')
	}
	report('HWTEST ORDINARY ACTIVITY broker recorded live metrics without Activity Monitor')
}

fn main() {
	report('HWTEST START closed-history')
	run_guest() or {
		report('HWTEST FAIL closed-history: ${err.msg()}')
		C.reboot(0x4321fedc)
		return
	}
	report('HWTEST PASS closed-history')
	C.reboot(0x4321fedc)
}
