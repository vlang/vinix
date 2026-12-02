// SPDX-License-Identifier: GPL-2.0-or-later
module main

import crypto.sha256
import os
import time

#include <fcntl.h>
#include <sys/ioctl.h>
#include <sys/reboot.h>
#include <unistd.h>

fn C.ioctl(int, u64, ...voidptr) int
fn C.reboot(int) int

const activity_path = '/usr/bin/vinix-activity'
const desktop_path = '/usr/bin/vinix-desktop'
const version_path = '/run/vinix-activity-version'

fn report(message string) {
	line := message + '\n'
	fd := C.open(c'/dev/console', C.O_WRONLY | C.O_CLOEXEC, 0)
	if fd >= 0 {
		C.write(fd, line.str, u32(line.len))
		C.close(fd)
	}
}

fn verify() !string {
	expected := os.read_lines('/etc/vinix/activity-sync-fixture')!
	if expected.len != 4 { return error('invalid guest input pins') }
	console := C.open(c'/dev/console', C.O_RDONLY | C.O_NONBLOCK | C.O_CLOEXEC, 0)
	if console < 0 { return error('cannot open the desktop console') }
	defer { C.close(console) }
	deadline := time.sys_mono_now() + 100 * time.second
	mut baseline_ready := false
	mut installed := ''
	mut graphics := 0
	for time.sys_mono_now() < deadline {
		installed = os.read_file(version_path) or { '' }
		if C.ioctl(console, 0x4b3b, &graphics) != 0 || graphics != 1 {
			time.sleep(250 * time.millisecond)
			continue
		}
		if !baseline_ready {
			if os.exists(version_path) || sha256.hexhash(os.read_file(activity_path)!) != expected[2] {
				return error('desktop began with an Activity Monitor other than the packaged build')
			}
			baseline_ready = true
			report('HWTEST ACTIVITY LIVE BASELINE PASS')
		}
		if installed == expected[0] + '\n' {
			info := os.lstat(activity_path)!
			if info.uid != 0 || info.mode & 0o177777 != 0o100755 {
				return error('the new Activity Monitor is missing root ownership or executable mode')
			}
			if sha256.hexhash(os.read_file(activity_path)!) != expected[1] {
				return error('the installed Activity Monitor differs from the published build')
			}
			if sha256.hexhash(os.read_file(desktop_path)!) != expected[3] {
				return error('live sync changed the packaged desktop executable')
			}
			return expected[1]
		}
		time.sleep(250 * time.millisecond)
	}
	return error('desktop and live version did not become ready (graphics ${graphics}, installed ${installed.trim_space()})')
}

fn main() {
	digest := verify() or {
		report('HWTEST FAIL activity-live-sync: ${err.msg()}')
		C.reboot(0x4321fedc)
		return
	}
	report('HWTEST PASS activity-live-sync ${digest}')
	C.reboot(0x4321fedc)
}
