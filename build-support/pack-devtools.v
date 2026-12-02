// SPDX-License-Identifier: GPL-2.0-or-later
module main

import devtoolsarchive
import os

fn pack() ! {
	if os.args.len != 3 {
		return error('usage: pack-devtools STAGING TEMPORARY_ARCHIVE')
	}
	epoch := devtoolsarchive.parse_epoch(os.getenv('SOURCE_DATE_EPOCH'))!
	devtoolsarchive.pack(os.args[1], os.args[2], epoch)!
}

fn main() {
	pack() or {
		eprintln('pack-devtools: ${err}')
		exit(1)
	}
}
