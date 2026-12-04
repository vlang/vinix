// SPDX-License-Identifier: GPL-2.0-only
module main

import os

fn main() {
	root := os.real_path(os.join_path(os.dir(@FILE), '..', '..'))
	work := os.join_path(os.temp_dir(), 'vinix-networkcore-${os.getpid()}')
	os.mkdir_all(work) or { panic(err) }
	defer { os.rmdir_all(work) or {} }
	for name in ['packet.v', 'napi.v', 'ratelimit.v'] {
		os.cp(root + '/kernel/linuxkpi/networkcore/' + name, work + '/' + name) or { panic(err) }
	}
	for name in ['networkcore_fixture.v', 'networkcore_packet_test.v', 'networkcore_napi_test.v', 'networkcore_ratelimit_test.v'] {
		os.cp(root + '/tests/linuxkpi/' + name, work + '/' + name) or { panic(err) }
	}
	os.write_file(work + '/v.mod', "Module { name: 'networkcore_fixture' }") or { panic(err) }
	mut process := os.new_process(os.getenv_opt('V') or { @VEXE })
	process.set_args(['-nocache', '-gc', 'none', '-manualfree', '-cc', 'clang', 'test', work])
	process.run()
	process.wait()
	code := process.code
	process.close()
	exit(code)
}
