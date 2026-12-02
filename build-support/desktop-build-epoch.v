// SPDX-License-Identifier: GPL-2.0-or-later
module main

import devtoolsarchive
import os

fn main() {
	if os.args.len != 2 {
		eprintln('Usage: desktop-build-epoch SOURCE_DATE_EPOCH')
		exit(2)
	}
	epoch := devtoolsarchive.parse_epoch(os.args[1]) or {
		eprintln(err)
		exit(2)
	}
	println(epoch)
}
