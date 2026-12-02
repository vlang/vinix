// SPDX-License-Identifier: GPL-2.0-or-later
module main

import os

#include <fcntl.h>
#include <sys/reboot.h>

fn C.reboot(int) int

fn main() {
	tag := os.read_file('/etc/vinix-release') or { panic(err) }
	line := 'TRIAL MEDIA release=${tag.trim_space()}\n'
	serial := C.open(c'/dev/com1', C.O_WRONLY)
	if serial < 0 || C.write(serial, line.str, uint(line.len)) != line.len {
		panic('cannot write the trial media marker')
	}
	C.close(serial)
	C.reboot(0x4321fedc)
}
