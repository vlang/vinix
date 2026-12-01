// SPDX-License-Identifier: GPL-2.0-or-later
module main

import os

#include <unistd.h>

fn C.execv(&char, &&char) i32

fn main() {
	// Terminal and X11 applications can inherit library paths to another Mesa
	// version. Set the private path before musl loads Vendetta and its drivers.
	os.setenv('LD_LIBRARY_PATH', '/usr/libexec/vinix-vendetta/usr/lib:/usr/libexec/vinix-vendetta/lib',
		true)
	mut argv := [&char(c'/usr/libexec/vinix-vendetta/vendetta')]
	for argument in os.args[1..] { argv << &char(argument.str) }
	argv << &char(unsafe { nil })
	C.execv(argv[0], &argv[0])
	eprintln('vendetta: ${os.error_posix()}')
	exit(127)
}
