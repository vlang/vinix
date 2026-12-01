// SPDX-License-Identifier: GPL-2.0-or-later
module main

import apkprovenance
import os

fn main() {
	if os.args.len != 5 {
		eprintln('Usage: alpine-provenance ARCH MIRROR PACKAGE_SELECTION DOWNLOAD_DIRECTORY')
		exit(2)
	}
	print(apkprovenance.record(os.args[1], os.args[2], os.args[3], os.args[4]) or {
		eprintln('alpine-provenance: ${err}')
		exit(1)
	})
}
