// SPDX-License-Identifier: GPL-2.0-or-later
// Replaces the graphical manager in the normal desktop startup fixture.
// The real boot init must start the installed collector before this probe.
module main

import eventcore
import os
import time

#include <sys/reboot.h>
#include <fcntl.h>
#include <unistd.h>

fn C.sethostname(&char, uint) int
fn C.reboot(int) int
fn C.sync()

fn report(message string) {
	device := $if arm64 { '/dev/console' } $else { '/dev/com1' }
	fd := C.open(device.str, C.O_WRONLY)
	if fd < 0 {
		println(message)
		return
	}
	line := message + '\n'
	C.write(fd, line.str, uint(line.len))
	C.close(fd)
}

fn check_collection() ! {
	if os.args.len < 2 || os.args[1] != 'graphical' {
		return error('desktop init did not use the graphical entry point')
	}
	if C.sethostname(c'audit-boot-test', 15) != 0 {
		return error('could not generate the boot audit event')
	}
	snapshot := eventcore.parse_snapshot(os.read_file('/proc/security_events')!)!
	pid := os.getpid()
	events := snapshot.events.filter(it.pid == pid && it.label == 'system/hostname/set' && !it.denied)
	if events.len != 1 {
		return error('kernel did not record the boot audit event')
	}
	expected := 'event boot=${snapshot.boot} seq=${events[0].sequence} '
	log := '/var/log/vinix-audit/events.log'
	for _ in 0 .. 100 {
		if contents := os.read_file(log) {
			if contents.contains(expected) {
				info := os.stat(log)!
				if info.uid != 0 || info.mode & 0o777 != 0o600 {
					return error('the boot audit log is not private to root')
				}
				mut process := os.new_process('/usr/sbin/vinix-security-events')
				process.set_args(['--status'])
				process.set_redirect_stdio()
				process.run()
				process.wait()
				status := process.stdout_slurp()
				process.close()
				if process.code != 0 || !status.contains('collector running\n') {
					return error('desktop collector did not report running: ${status}')
				}
				return
			}
		}
		time.sleep(50 * time.millisecond)
	}
	return error('desktop init did not save the early security event')
}

fn main() {
	report('HWTEST START audit-boot')
	check_collection() or {
		report('HWTEST FAIL audit-boot: ${err.msg()}')
		C.sync()
		C.reboot(0x4321fedc)
		exit(1)
	}
	report('HWTEST PASS audit-boot')
	C.sync()
	C.reboot(0x4321fedc)
}
