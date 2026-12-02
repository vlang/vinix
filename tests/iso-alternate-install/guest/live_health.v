// SPDX-License-Identifier: GPL-2.0-or-later
module main

import desktop.diagnosticlog
import desktop.sessionipc
import json2
import os
import time

#include <sys/stat.h>

const live_samples = 3
const live_home = '/run/user/1000'

struct DesktopStatus {
	version int @[required]
	state   string @[required]
}

struct LiveSample {
	challenge string
	boot_id   string
	state     string
}

fn read_serial(fd int, bytes &u8, length int) ! {
	mut offset := 0
	for offset < length {
		count := C.read(fd, unsafe { bytes + offset }, u32(length - offset))
		if count < 0 && C.errno == C.EINTR { continue }
		if count <= 0 { return error('cannot read installed boot challenge') }
		offset += int(count)
	}
}

fn validate_nonce(mut nonce [65]u8) ! {
	if nonce[64] != `\n` { return error('invalid installed boot challenge frame') }
	for i in 0 .. 64 {
		value := nonce[i]
		if !(value >= `0` && value <= `9`) && !(value >= `a` && value <= `f`) {
			return error('invalid installed boot challenge digit')
		}
	}
	nonce[64] = 0
}

fn write_serial(fd int, message string) ! {
	line := message + '\n'
	if C.write(fd, line.str, uint(line.len)) != line.len { return error('partial live health reply') }
}

fn poll_desktop() bool {
	return (sessionipc.session_call('take', []) or { return false }) == 'empty'
}

fn sample_live_desktop(serial int, boot_id string, pause_pid int) ! {
	write_serial(serial, 'INSTALLED LIVE READY')!
	for index in 0 .. live_samples {
		mut nonce := [65]u8{}
		read_serial(serial, unsafe { &nonce[0] }, nonce.len)!
		validate_nonce(mut nonce)!
		code, output, diagnostic := capture(ready_command, ['diagnostics', 'desktop-health'])
		status := json2.decode[DesktopStatus](output)!
		if diagnostic != '' || status.version != 1 || status.state !in ['starting', 'responsive', 'stalled', 'unavailable']
			|| code != if status.state == 'responsive' { 0 } else { 1 } {
			return error('invalid desktop health command output')
		}
		sample := LiveSample{unsafe { tos(&nonce[0], 64) }, boot_id, status.state}
		if index == 0 && pause_pid > 0 && C.kill(pause_pid, C.SIGSTOP) != 0 {
			return error('cannot pause candidate desktop polling')
		}
		write_serial(serial, 'INSTALLED LIVE SAMPLE ' + json2.encode(sample))!
	}
	// The workstation supervises the running fixture and owns the reset.
	for { time.sleep(time.second) }
}

fn fixture_desktop(serial int, boot_id string, stall bool) ! {
	if C.setgid(1000) != 0 || C.setuid(1000) != 0 { return error('cannot enter the desktop account') }
	broker := sessionipc.session_start_broker(live_home) or { return error('cannot start the session broker') }
	defer { C.kill(broker, C.SIGTERM) }
	mut ready := false
	for _ in 0 .. 40 {
		if poll_desktop() {
			ready = true
			break
		}
		time.sleep(50 * time.millisecond)
	}
	if !ready { return error('the session broker did not answer the desktop poll') }
	// The serial read blocks in the guest. Keep it in an observer process,
	// away from the parent that owns the private compositor connection.
	pause_pid := if stall { os.getpid() } else { 0 }
	observer := C.fork()
	if observer < 0 { return os.error_posix() }
	if observer == 0 {
		sessionipc.session_close_control()
		sample_live_desktop(serial, boot_id, pause_pid) or {
			write_serial(serial, 'VINIX SLOT FAIL ${err.msg()}') or {}
			C._exit(1)
		}
		C._exit(0)
	}
	defer { C.kill(observer, C.SIGTERM) }
	for {
		mut status := 0
		if C.waitpid(observer, &status, C.WNOHANG) != 0 { return error('live health observer exited') }
		if !poll_desktop() { return error('desktop poll failed') }
		time.sleep(250 * time.millisecond)
	}
}

fn serve_live_health(serial int, stall bool) ! {
	if !os.is_executable('/usr/bin/vinix-session') { return error('the signed slot has no live health helper') }
	os.mkdir_all(live_home)!
	os.chmod(live_home, 0o700)!
	os.chown(live_home, 1000, 1000)!
	boot_id := diagnosticlog.current_boot_id()!
	pid := C.fork()
	if pid < 0 { return os.error_posix() }
	if pid == 0 {
		fixture_desktop(serial, boot_id, stall) or {
			write_serial(serial, 'VINIX SLOT FAIL ${err.msg()}') or {}
			C._exit(1)
		}
		C._exit(0)
	}
	mut status := 0
	if C.waitpid(pid, &status, 0) != pid || status != 0 { return error('live desktop fixture exited') }
}
