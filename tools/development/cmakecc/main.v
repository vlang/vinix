// SPDX-License-Identifier: GPL-2.0-or-later
module main

import os

fn main() {
	bin := os.dir(os.executable())
	args := os.args[1..]
	// Alpine GCC's system headers stay at /usr/include when the driver is relocated.
	mut forwarded := []string{cap: args.len + 2}
	if '-nostdinc' !in args {
		forwarded << ['-isystem', os.join_path(os.dir(bin), 'include')]
	}
	forwarded << args
	os.execvp(os.join_path(bin, 'gcc'), forwarded) or {
		eprintln('cc: ${err}')
		exit(1)
	}
}
