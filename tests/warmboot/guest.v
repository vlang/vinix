// SPDX-License-Identifier: GPL-2.0-or-later
module main

import os
import time

fn main() {
	mut console := os.open_file('/dev/console', 'w') or { panic(err) }
	console.writeln('HWTEST START entry') or { panic(err) }
	console.writeln('HWTEST PASS entry') or { panic(err) }
	console.close()
	for {
		time.sleep(time.second)
	}
}
