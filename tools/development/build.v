// SPDX-License-Identifier: GPL-2.0-or-later
module main

import devcore
import json2
import os

fn main() {
	args := os.args[1..]
	if args.len == 2 && args[0] == 'hash' {
		hash := if os.is_dir(args[1]) {
			devcore.tree_hash(args[1])!
		} else {
			devcore.file_hash(args[1])!
		}
		println(hash)
		return
	}
	if args.len >= 5 && args[0] == 'kernel-plan' {
		plan := devcore.arm64_kernel_plan(devcore.Pin{os.abs_path(args[1]), args[2]}, args[3], args[4..]) or {
			eprintln(err)
			exit(1)
		}
		println(json2.encode(plan, prettify: true))
		return
	}
	if args.len != 3 || args[0] != 'build' {
		println('Usage: vinix-build hash PATH | build PLAN.json FRESH-OUTPUT-DIRECTORY')
		println('       vinix-build kernel-plan SOURCE SOURCE-SHA256 V-ROOT SDK-PATH ...')
		exit(if args in [['--help'], []string{}] { 0 } else { 2 })
	}
	devcore.enable_interrupts(5) or { eprintln(err); exit(1) }
	devcore.build(os.read_file(args[1])!, args[2]) or {
		eprintln(err)
		exit(1)
	}
}
