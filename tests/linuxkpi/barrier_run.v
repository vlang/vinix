// SPDX-License-Identifier: GPL-2.0-only
// Compile unchanged production barrier bodies, then inspect the machine code
// and emitted compiler clobbers. No device or timing model substitutes a fence.
module main

import hosttest
import os

fn checked(argv []string, log string) !string {
	result := hosttest.capture(argv, log, 120, os.environ())!
	if result.code != 0 { return error('Command failed: ' + log + '\n' + result.stdout + result.stderr) }
	return result.stdout
}

fn function_body(disassembly string, symbol string) !string {
	marker := '<' + symbol + '>:'
	if !disassembly.contains(marker) { return error('Missing barrier export: ' + symbol) }
	return disassembly.all_after(marker).all_before('\n\n')
}

fn contains_instruction(body string, expected string) bool {
	for line in body.split_into_lines() {
		if !line.contains(':') { continue }
		instruction := line.all_after(':').trim_space().fields().join(' ')
		if instruction == expected { return true }
	}
	return false
}

fn verify_arch(source string, work string, arch string, triple string,
	expected []string) ! {
	generated := work + '/barrier-' + arch + '.c'
	hosttest.generate_module(source, generated, arch, ['nofloat', 'linuxkpi'])!
	code := os.read_file(generated)!
	names := ['mb', 'rmb', 'wmb', 'dma_mb', 'dma_rmb', 'dma_wmb']
	for name in names {
		symbol := 'vinix_linuxkpi_' + name
		marker := 'void ' + symbol + '('
		if !code.contains(marker) { return error('Missing generated definition: ' + symbol) }
		body := code.all_after_last(marker).all_after('{').all_before('}')
		if !body.contains('"memory"') { return error('Missing compiler memory clobber: ' + symbol) }
	}
	for optimization in ['-O0', '-O2'] {
		tag := arch + optimization
		object := work + '/' + tag + '.o'
		checked(['clang', '-target', triple, '-std=gnu11', '-ffreestanding',
			'-fno-builtin', '-fno-stack-protector', optimization,
			'-I', hosttest.root() + '/kernel/c', '-c', generated, '-o', object],
			work + '/' + tag + '-compile.log')!
		undefined := checked(['llvm-nm', '--undefined-only', object],
			work + '/' + tag + '-undefined.log')!
		if undefined.trim_space() != '' { return error('Barrier acquired runtime imports: ' + undefined) }
		disassembly := checked(['llvm-objdump', '-d', '--no-show-raw-insn', object],
			work + '/' + tag + '-disassembly.log')!
		for index, name in names {
			body := function_body(disassembly, 'vinix_linuxkpi_' + name)!
			if !contains_instruction(body, expected[index]) {
				return error('Missing ' + expected[index] + ' in ' + tag + ' ' + name + '\n' + body)
			}
		}
	}
	println('LinuxKPI ' + arch + ': six real barriers, memory clobbers, no imports at O0/O2')
}

fn main() {
	run() or { eprintln(err); exit(1) }
}

fn run() ! {
	work := hosttest.work_dir(os.getenv('VINIX_TEST_STATE'), 'vinix-linuxkpi-barriers-')!
	source := work + '/linuxkpi'
	os.mkdir_all(source)!
	os.cp(hosttest.root() + '/kernel/linuxkpi/barrier_d_linuxkpi.v', source + '/core.v')!
	verify_arch(source, work, 'amd64', 'x86_64-unknown-linux-gnu',
		['mfence', 'lfence', 'sfence', 'mfence', 'lfence', 'sfence'])!
	verify_arch(source, work, 'arm64', 'aarch64-unknown-linux-gnu',
		['dsb sy', 'dsb ld', 'dsb st', 'dmb osh', 'dmb oshld', 'dmb oshst'])!
	println('Barrier audit state: ' + work)
}
