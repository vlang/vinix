// SPDX-License-Identifier: GPL-2.0-or-later
module main

import os

fn section(source string, begin string, end string) !string {
	start := source.index(begin) or { return error('missing production boundary: ' + begin) }
	finish := source.index_after(end, start + begin.len) or {
		return error('missing production boundary: ' + end)
	}
	return source[start..finish]
}

fn main() {
	fixture := os.dir(@FILE)
	repository := os.real_path(os.join_path(fixture, '..', '..'))
	kernel := os.getenv_opt('VINIX_KERNEL_DIR') or { os.join_path(repository, 'kernel') }
	output := os.getenv_opt('VINIX_TEST_STATE') or {
		os.join_path(os.temp_dir(), 'vinix-file-io-' + os.getpid().str())
	}
	if os.exists(output) { panic('VINIX_TEST_STATE must name a new directory: ' + output) }
	os.cp_all(os.join_path(fixture, 'fixture'), output, false)!
	// Copy the complete production helper without rewriting any operation.
	os.cp(os.join_path(kernel, 'file', 'io.v'), os.join_path(output, 'file', 'io.v'))!
	resource := os.read_file(os.join_path(kernel, 'resource', 'resource.v'))!
	capability := section(resource, 'pub interface SleepableIOResource {',
		'// A descriptor can support mapping, ioctls or size queries')!
	os.write_file(os.join_path(output, 'resource', 'capability.v'),
		'module resource\nfn C.__builtin_alloca(uint) voidptr\n' + capability)!
	os.write_file(os.join_path(output, 'v.mod'), "Module { name: 'file_io_fixture' }\n")!
	mut child := os.new_process(os.getenv_opt('VEXE') or { @VEXE })
	child.set_args(['-enable-globals', '-path', output + '|@vlib|@vmodules', 'test',
		os.join_path(output, 'file')])
	child.run()
	child.wait()
	println('file I/O fixture state: ' + output)
	if child.code != 0 { exit(child.code) }
}
