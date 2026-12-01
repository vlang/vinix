// SPDX-License-Identifier: GPL-2.0-or-later
module main

import apkprovenance
import cachecli
import os

fn run(args []string) ! {
	if args.len == 4 {
		print(apkprovenance.record(args[0], args[1], args[2], args[3])!)
		return
	}
	if args.len != 7 || args[0] != 'stage' {
		return error_with_code('Usage: alpine-provenance ARCH MIRROR PACKAGE_SELECTION DOWNLOAD_DIRECTORY\n       alpine-provenance stage toolchain|utilities STAGING ARCH MIRROR PACKAGE_SELECTION DOWNLOAD_DIRECTORY', 2)
	}
	member := match args[1] {
		'toolchain' { apkprovenance.toolchain_receipt_path }
		'utilities' { apkprovenance.utilities_receipt_path }
		else { return error_with_code('expected toolchain or utilities', 2) }
	}
	if args[2] == '' || !os.is_dir(args[2]) {
		return error('expected an existing staging directory')
	}
	destination := args[2].trim_right('/') + member
	content := apkprovenance.record(args[3], args[4], args[5], args[6])!
	cachecli.publish(destination, content)!
	os.chmod(destination, 0o644)!
}

fn main() {
	run(os.args[1..]) or {
		eprintln('alpine-provenance: ${err}')
		exit(if err.code() == 2 { 2 } else { 1 })
	}
}
