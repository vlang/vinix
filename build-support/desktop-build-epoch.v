// SPDX-License-Identifier: GPL-2.0-or-later
module main

import devtoolsarchive
import os

fn main() {
	epoch := devtoolsarchive.parse_epoch(os.getenv('SOURCE_DATE_EPOCH')) or {
		eprintln(err)
		exit(2)
	}
	println(epoch)
}
