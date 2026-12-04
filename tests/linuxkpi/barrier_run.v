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

fn references_symbol(body string, symbol string) bool {
	for line in body.split_into_lines() {
		fields := line.fields()
		if fields.len < 2 { continue }
		last := fields[fields.len - 1]
		if last == symbol || last.all_before('-0x') == symbol
			|| last == '<' + symbol + '>' { return true }
	}
	return false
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
		implementation := 'linuxkpi__device_' + name
		marker := 'void ' + implementation + '('
		if !code.contains(marker) { return error('Missing generated implementation: ' + implementation) }
		body := code.all_after_last(marker).all_after('{').all_before('}')
		if !body.contains('"memory"') { return error('Missing compiler memory clobber: ' + implementation + '\n' + body) }
		// Pinned V emits an external ABI wrapper around each module export.
		// Check that it forwards to the exact production body, not an unrelated
		// function which happens to contain the requested instruction.
		export_marker := 'void ' + symbol + '('
		if !code.contains(export_marker) { return error('Missing generated export: ' + symbol) }
		export_body := code.all_after_last(export_marker).all_after('{').all_before('}')
		if !export_body.contains(implementation + '();') {
			return error('Export does not call its barrier implementation: ' + symbol + '\n' + export_body)
		}
	}
	for optimization in ['-O0', '-O2'] {
		tag := arch + optimization
		object := work + '/' + tag + '.o'
		checked(['clang', '-target', triple, '-std=gnu11', '-ffreestanding',
			'-fno-builtin', '-fno-stack-protector', '-nostdinc', optimization,
			'-isystem', hosttest.root() + '/kernel/freestnd-c-hdrs',
			'-I', hosttest.root() + '/kernel/c', '-c', generated, '-o', object],
			work + '/' + tag + '-compile.log')!
		undefined := checked(['llvm-nm', '--undefined-only', object],
			work + '/' + tag + '-undefined.log')!
		if undefined.trim_space() != '' { return error('Barrier acquired runtime imports: ' + undefined) }
		disassembly := checked(['llvm-objdump', '-dr', '--no-show-raw-insn', object],
			work + '/' + tag + '-disassembly.log')!
		for index, name in names {
			implementation := 'linuxkpi__device_' + name
			body := function_body(disassembly, implementation)!
			if !contains_instruction(body, expected[index]) {
				return error('Missing ' + expected[index] + ' in ' + tag + ' ' + implementation + '\n' + body)
			}
			export_body := function_body(disassembly, 'vinix_linuxkpi_' + name)!
			// O0 preserves the call relocation; O2 may inline the same barrier.
			if !contains_instruction(export_body, expected[index])
				&& !references_symbol(export_body, implementation) {
				return error('Export machine code neither contains nor invokes its barrier: '
					+ tag + ' ' + name + '\n' + export_body)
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
