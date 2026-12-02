// SPDX-License-Identifier: GPL-2.0-or-later
module main

import boottools
import os

fn main() {
	boottools.pixel_cli(os.args[1..]) or {
		eprintln(err)
		exit(1)
	}
}
