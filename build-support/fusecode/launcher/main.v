// SPDX-License-Identifier: GPL-2.0-or-later
module main

import os

#include <unistd.h>

fn C.execv(&char, &&char) i32

fn main() {
	runtime := '/usr/libexec/vinix-fusecode'
	os.setenv('EGL_PLATFORM', 'surfaceless', true)
	os.setenv('LIBGL_ALWAYS_SOFTWARE', '1', true)
	os.setenv('LIBGL_DRIVERS_PATH', runtime + '/dri', true)
	os.setenv('LD_LIBRARY_PATH', runtime + '/lib', true)
	os.setenv('LP_NUM_THREADS', '2', false)
	os.setenv('UI2_FONT', runtime + '/fonts/Roboto-Regular.ttf', false)
	os.setenv('UI2_FONT_BOLD', runtime + '/fonts/Roboto-Bold.ttf', false)
	os.setenv('UI2_FONT_SYMBOLS', runtime + '/fonts/MaterialIcons-Regular.ttf', false)
	mut argv := [&char(c'/usr/libexec/vinix-fusecode/fusecode')]
	for argument in os.args[1..] { argv << argument.str }
	argv << &char(unsafe { nil })
	C.execv(argv[0], &argv[0])
	eprintln('fusecode: ${os.error_posix()}')
	exit(127)
}
