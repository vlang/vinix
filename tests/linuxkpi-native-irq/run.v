// SPDX-License-Identifier: GPL-2.0-only
module main

import os

fn shell_quote(value string) string {
	return "'" + value.replace("'", "'\\''") + "'"
}

fn main() {
	repository := os.real_path(os.join_path(os.dir(@FILE), '..', '..'))
	fixtures := os.join_path(repository, 'tests', 'linuxkpi-native-irq')
	mut output := os.getenv('VINIX_TEST_STATE')
	if output == '' {
		output = os.join_path(os.temp_dir(), 'vinix-native-irq-' + os.getpid().str())
	}
	if os.exists(output) {
		eprintln('VINIX_TEST_STATE must name a new directory: ' + output)
		exit(1)
	}
	os.mkdir_all(output) or { panic(err) }
	source := os.join_path(output, 'linuxkpi')
	modules := os.join_path(output, 'modules')
	os.mkdir_all(source) or { panic(err) }
	os.mkdir_all(modules) or { panic(err) }
	os.cp(os.join_path(repository, 'kernel', 'linuxkpi', 'pci_irq_native_amd64_d_linuxkpi.v'),
		os.join_path(source, 'native.v')) or { panic(err) }
	os.cp(os.join_path(repository, 'kernel', 'linuxkpi', 'pci_msix_native_amd64_d_linuxkpi.v'),
		os.join_path(source, 'msix_native.v')) or { panic(err) }
	os.cp(os.join_path(fixtures, 'msix_fixture.v'),
		os.join_path(source, 'msix_fixture.v')) or { panic(err) }
	os.cp(os.join_path(fixtures, 'msix_cases_test.v'),
		os.join_path(source, 'msix_cases_test.v')) or { panic(err) }
	os.cp(os.join_path(fixtures, 'fixture.v'),
		os.join_path(source, 'fixture.v')) or { panic(err) }
	os.cp(os.join_path(fixtures, 'cases_test.v'),
		os.join_path(source, 'cases_test.v')) or { panic(err) }
	for name in ['devcore', 'katomic', 'klock', 'pci', 'sched', 'x86/apic', 'x86/cpu/local', 'x86/hpet', 'x86/idt'] {
		target := os.join_path(modules, name)
		os.mkdir_all(target) or { panic(err) }
		os.cp(os.join_path(fixtures, 'modules', name, 'core.v'),
			os.join_path(target, 'core.v')) or { panic(err) }
	}
	os.write_file(os.join_path(source, 'v.mod'), "Module { name: 'native_irq_fixture' }\n") or { panic(err) }
	os.mkdir_all(os.join_path(source, 'include')) or { panic(err) }
	for name in ['pci_config.h', 'linuxkpi_pci_irq_native.h', 'stack_slots.h'] {
		os.cp(os.join_path(repository, 'kernel', 'c', name), os.join_path(source, 'include', name)) or { panic(err) }
	}
	for item in [['linuxkpi/pcimsicore', 'linuxkpi/pcimsicore', 'core.v'],
		['linuxkpi/pcimsixcore', 'linuxkpi/pcimsixcore', 'core.v'],
		['x86/kio', 'x86/kio', 'kio.v'],
		['x86/idt/vectorpool', 'x86/idt/vectorpool', 'core.v'],
		['pci', 'pci', 'capabilities.v']] {
		target := os.join_path(modules, item[1])
		os.mkdir_all(target) or { panic(err) }
		os.cp(os.join_path(repository, 'kernel', item[0], item[2]),
			os.join_path(target, item[2])) or { panic(err) }
	}
	vexe := os.getenv_opt('VEXE') or { @VEXE }
	search_path := modules + '|@vlib|@vmodules'
	command := shell_quote(vexe) + ' -enable-globals -path ' + shell_quote(search_path)
		+ ' test ' + shell_quote(source)
	result := os.execute(command)
	print(result.output)
	println('native IRQ fixture state: ' + output)
	if result.exit_code != 0 { exit(result.exit_code) }
}

