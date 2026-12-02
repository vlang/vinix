// SPDX-License-Identifier: GPL-2.0-or-later
module main

import os

#include <sys/reboot.h>
#include <unistd.h>
#include <fcntl.h>

fn C.reboot(int) int
fn C.sync()

fn report(message string) {
	serial := C.open(c'/dev/com1', C.O_WRONLY)
	if serial < 0 { println(message); return }
	line := message + '\n'
	C.write(serial, line.str, uint(line.len))
	C.close(serial)
}

fn verify() ! {
	release := os.read_file('/etc/vinix-release')!.trim_space()
	mut root := ''
	for line in os.read_file('/proc/mounts')!.split_into_lines() {
		fields := line.fields()
		if fields.len >= 3 && fields[1] == '/' { root = fields[2] }
	}
	if root == 'tmpfs' {
		report('VINIX SLOT LIVE ${release}')
		return
	}
	if root != 'ext2' || os.read_file('/.vinix-image-id')!.trim_space() == '' {
		return error('expected a prepared installed ext2 root')
	}
	path := '/root/persistent-slot-marker'
	marker := 'private data for ${release}\n'
	if os.exists(path) {
		if os.read_file(path)! != marker { return error('wrong persistent marker') }
		report('VINIX SLOT EXISTING ${release}')
	} else {
		os.write_file(path, marker)!
		C.sync()
		report('VINIX SLOT CREATED ${release}')
	}
}

fn main() {
	verify() or { report('VINIX SLOT FAIL ${err}') }
	C.sync()
	C.reboot(0x4321fedc)
}
