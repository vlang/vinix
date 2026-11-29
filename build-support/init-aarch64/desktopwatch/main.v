// SPDX-License-Identifier: GPL-2.0-or-later
// Copyright (c) 2026 Alexander Medvednikov

// vinix-desktop-watchdog: init starts it beside the desktop. If the desktop
// has not drawn its first frame 45 seconds later (the console is still in
// text mode, which it leaves when the desktop presents), it writes `t` to
// /proc/sysrq-trigger: the kernel prints every thread and the system call it
// is in on that console. It does so again at 90 seconds, to show whether
// anything moved. On a machine with no serial port this is the only way to
// see where a desktop that never appears has stopped.
module main

import os
import time

#include <fcntl.h>
#include <sys/ioctl.h>

fn C.ioctl(fd i32, request u64, args ...voidptr) i32

const kdgetmode = u64(0x4b3b)
const kd_graphics = i32(1)
const wait = 45 * time.second

// desktop_drew reports that the console is in graphics mode.
fn desktop_drew() bool {
	fd := C.open(c'/dev/console', C.O_RDONLY | C.O_NOCTTY | C.O_CLOEXEC)
	if fd < 0 {
		return false
	}
	mut mode := i32(0)
	ok := C.ioctl(fd, kdgetmode, &mode) == 0
	C.close(fd)
	return ok && mode == kd_graphics
}

fn main() {
	for round in 1 .. 3 {
		time.sleep(wait)
		if desktop_drew() {
			return
		}
		println('\nvinix-desktop-watchdog: no desktop frame after ${round * 45} s; every thread and its system call:')
		// Each step is reported, so a dump that never comes still says where
		// it stopped: opening /proc, or inside the kernel's dump.
		mut trigger := os.open_file('/proc/sysrq-trigger', 'w') or {
			println('vinix-desktop-watchdog: cannot open /proc/sysrq-trigger: ${err.msg()}')
			continue
		}
		println('vinix-desktop-watchdog: asking the kernel for the dump')
		trigger.write_string('t') or {
			println('vinix-desktop-watchdog: cannot write /proc/sysrq-trigger: ${err.msg()}')
		}
		trigger.close()
		println('vinix-desktop-watchdog: dump finished')
	}
}
