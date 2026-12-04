// SPDX-License-Identifier: GPL-2.0-only
// Exercise the production arithmetic unchanged, without unrelated kernel ABI.
module main

import os

fn main() {
	root := os.real_path(os.join_path(os.dir(@FILE), '..', '..'))
	work := os.join_path(os.temp_dir(), 'vinix-network-arithmetic-${os.getpid()}')
	os.mkdir(work) or { panic(err) }
	defer { os.rmdir_all(work) or {} }
	os.cp(root + '/kernel/linuxkpi/networkheadercore/arithmetic.v',
		work + '/arithmetic.v') or { panic(err) }
	os.cp(root + '/tests/linuxkpi/network_arithmetic_test.v',
		work + '/arithmetic_test.v') or { panic(err) }
	os.write_file(work + '/v.mod', "Module { name: 'network_arithmetic_fixture' }") or { panic(err) }
	mut process := os.new_process(os.getenv_opt('V') or { @VEXE })
	process.set_args(['-nocache', '-gc', 'none', '-manualfree', '-cc', 'clang', 'test', work])
	process.run()
	process.wait()
	code := process.code
	process.close()
	exit(code)
}
