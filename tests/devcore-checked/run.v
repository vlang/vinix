// SPDX-License-Identifier: GPL-2.0-only
module main

import os

fn shell_quote(value string) string {
	return "'" + value.replace("'", "'\\''") + "'"
}

fn main() {
	repository := os.real_path(os.join_path(os.dir(@FILE), '..', '..'))
	fixtures := os.join_path(repository, 'tests', 'devcore-checked')
	mut output := os.getenv('VINIX_TEST_STATE')
	if output == '' {
		output = os.join_path(os.temp_dir(), 'vinix-devcore-checked-' + os.getpid().str())
	}
	if os.exists(output) {
		eprintln('VINIX_TEST_STATE must name a new directory: ' + output)
		exit(1)
	}
	os.mkdir_all(output) or { panic(err) }
	source := os.join_path(output, 'devcore')
	modules := os.join_path(output, 'modules')
	os.mkdir_all(source) or { panic(err) }
	os.mkdir_all(modules) or { panic(err) }
	os.cp(os.join_path(repository, 'kernel', 'devcore', 'core.v'),
		os.join_path(source, 'core.v')) or { panic(err) }
	os.cp(os.join_path(fixtures, 'fixture.v'),
		os.join_path(source, 'fixture.v')) or { panic(err) }
	os.cp(os.join_path(fixtures, 'cases_test.v'),
		os.join_path(source, 'cases_test.v')) or { panic(err) }
	for name in ['acpisync', 'katomic', 'klock', 'pci'] {
		target := os.join_path(modules, name)
		os.mkdir_all(target) or { panic(err) }
		os.cp(os.join_path(fixtures, 'modules', name, 'core.v'),
			os.join_path(target, 'core.v')) or { panic(err) }
	}
	vexe := os.getenv_opt('VEXE') or { @VEXE }
	search_path := modules + '|@vlib|@vmodules'
	command := shell_quote(vexe) + ' -enable-globals -path ' + shell_quote(search_path)
		+ ' test ' + shell_quote(source)
	result := os.execute(command)
	print(result.output)
	println('devcore fixture state: ' + output)
	if result.exit_code != 0 { exit(result.exit_code) }
}
