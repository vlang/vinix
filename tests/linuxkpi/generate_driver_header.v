// SPDX-License-Identifier: GPL-2.0-or-later
module main

import hosttest
import os

fn main() {
	if os.args.len != 4 || os.args[1] !in ['elf', 'mm'] {
		eprintln('Usage: generate_driver_header.v elf|mm ORIGINAL OUTPUT')
		exit(2)
	}
	kind := if os.args[1] == 'elf' { hosttest.DriverHeader.elf } else { hosttest.DriverHeader.mm }
	hosttest.generate_driver_header(kind, os.args[2], os.args[3]) or {
		eprintln(err)
		exit(1)
	}
}
