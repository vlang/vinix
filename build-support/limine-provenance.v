// SPDX-License-Identifier: GPL-2.0-or-later
module main

import limineprovenance
import os

fn main() {
	if os.args.len != 9 {
		eprintln('Usage: limine-provenance ISO_ROOT ARCH VERSION BINARY_ARCHIVE BINARY_SHA256 SOURCE_SHA256 EXTRACTED_BINARY_DIR PATCH')
		exit(2)
	}
	limineprovenance.stage(os.args[1], os.args[2], os.args[3], os.args[4], os.args[5], os.args[6],
		os.args[7], os.args[8]) or {
		eprintln('limine-provenance: ${err}')
		exit(1)
	}
}
