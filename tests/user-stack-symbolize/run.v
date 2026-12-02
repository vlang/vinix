// SPDX-License-Identifier: GPL-2.0-or-later
module main

import crypto.sha256
import encoding.hex
import hwhost
import json2
import os

struct ResolvedSource {
	file string
	line int
}

struct ResolvedFrame {
	address        string
	object_address string
	status         string
	function       string
	source         ?ResolvedSource
}

struct Resolution {
	frames []ResolvedFrame
}

fn command(executable string, args []string, log string) !os.Result {
	mut child := os.new_process(executable)
	defer { child.close() }
	child.set_args(args)
	child.set_redirect_stdio_merged()
	child.run()
	if child.pid <= 0 { return error('could not launch ${executable}') }
	output := child.stdout_slurp()
	child.wait()
	os.write_file(log, output)!
	return os.Result{ output: output, exit_code: child.code }
}

fn checked(executable string, args []string, log string) ! {
	result := command(executable, args, log)!
	if result.exit_code != 0 { return error('${executable} failed. See ${log}') }
}

fn payload(serial string, label string) ![]u8 {
	prefix := 'HWTEST ${label} '
	lines := serial.split_into_lines().filter(it.starts_with(prefix))
	if lines.len != 1 { return error('expected exactly one ${label} record') }
	return hex.decode(lines[0][prefix.len..].trim_space())
}

fn run() ! {
	if os.args.len != 5 || os.args[1] !in ['aarch64', 'x86_64'] {
		return error('usage: run.v aarch64|x86_64 KERNEL SYMBOLIZER NEW_STATE_DIR')
	}
	state := os.abs_path(os.args[4])
	os.mkdir(state, mode: 0o700)!
	arch := os.args[1]
	root := hwhost.find_root(@FILE)!
	host := hwhost.find_host(root, arch, '')!
	kernel := os.abs_path(os.args[2])
	symbolizer := os.abs_path(os.args[3])
	stage := state + '/stage'
	os.mkdir_all(stage + '/usr/bin')!
	os.mkdir_all(stage + '/lib')!
	// Keep the production collector identical to the other diagnostics tests.
	diagnostics := hwhost.build_program_with_flags(host, root + '/desktop/services/diagnostics',
		state + '/build', 'vinix-diagnostics', ['.'], ['-manualfree'])!
	os.cp(diagnostics, stage + '/usr/bin/vinix-diagnostics')!
	// Compile the init fixture as a native PIE with a known frame-pointer chain.
	generated := state + '/guest.c'
	actor := state + '/fixture.elf'
	checked(host.v, ['-os', 'linux', '-arch', if arch == 'aarch64' { 'arm64' } else { 'amd64' },
		'-g', '-gc', 'none', '-d', 'no_backtrace', '-d', 'no_segfault_handler', '-o', generated,
		os.dir(@FILE) + '/guest.c.v'], state + '/generate.log')!
	compiler := os.getenv_opt('STACK_FIXTURE_CC') or { arch + '-linux-musl-gcc' }
	libc := command(compiler, ['-print-file-name=libc.so'], state + '/toolchain.log')!
	if libc.exit_code != 0 || !os.is_file(libc.output.trim_space()) {
		return error('cannot locate target musl loader')
	}
	loader := 'ld-musl-${arch}.so.1'
	os.cp(libc.output.trim_space(), stage + '/lib/' + loader)!
	os.symlink(loader, stage + '/lib/libc.so')!
	dwarf_version := if arch == 'aarch64' { '5' } else { '4' }
	mut args := ['-g', '-gdwarf-${dwarf_version}', '-pie', '-fPIE', '-fno-omit-frame-pointer', '-fno-optimize-sibling-calls', '-O1',
		'-w', '-fpermissive', '-D_GNU_SOURCE',
		'-Wl,-z,max-page-size=${if arch == 'aarch64' { 16384 } else { 4096 }}',
		'-Wl,--dynamic-linker=/lib/${loader}', '-o', actor, generated]
	runtime := os.dir(os.real_path(host.v)) + '/vlib/os/execute_capture_nix.c'
	if os.is_file(runtime) { args << runtime }
	args << ['-lm', '-lpthread']
	checked(compiler, args, state + '/link.log')!
	elf := os.read_bytes(actor)!
	if elf.len < 64 || elf[16] != 3 || elf[17] != 0 { return error('guest fixture is not ET_DYN') }
	outcome := hwhost.run_scenario(host, hwhost.Scenario{
		name:      'user-stack-symbolize'
		about:     'offline symbolization of a real PIE stack captured in Vinix'
		arches:    [arch]
		required:  ['HWTEST START user-stack-symbolize', 'HWTEST PASS user-stack-symbolize']
		forbidden: ['HWTEST FAIL user-stack-symbolize']
		ending:    .running
	}, hwhost.Run{ kernel: kernel, guest: actor, extras: stage, state: state + '/boot', timeout: 60 })
	if !outcome.passed { return error('${outcome.reason}\n${outcome.tail.join('\n')}') }
	serial := os.read_file(outcome.state + '/serial.log')!
	stack := payload(serial, 'STACK')!
	maps := payload(serial, 'MAPS')!
	os.write_file_array(state + '/stack.json', stack)!
	os.write_file_array(state + '/maps', maps)!
	stack_pin := sha256.sum(stack).hex()
	maps_pin := sha256.sum(maps).hex()
	elf_pin := sha256.sum(elf).hex()
	os.write_file(state + '/SHA256SUMS', '${stack_pin}  stack.json\n${maps_pin}  maps\n${elf_pin}  fixture.elf\n')!
	inputs := [state + '/stack.json', stack_pin, state + '/maps', maps_pin, '/sbin/init', actor,
		elf_pin]
	result := command(symbolizer, inputs, state + '/symbolized.json')!
	resolved := json2.decode[Resolution](result.output) or { Resolution{} }
	if result.exit_code != 0 || resolved.frames.len == 0
		|| resolved.frames[0].function != 'stack_fixture_block'
		|| resolved.frames[0].status != 'symbolized'
		|| resolved.frames[0].object_address == resolved.frames[0].address || resolved.frames[0].source != none {
		return error('blocked fixture symbol missing. See ${state}/symbolized.json')
	}
	line_inputs := ['--source-lines', ...inputs]
	with_lines := command(symbolizer, line_inputs, state + '/symbolized-source.json')!
	with_source := json2.decode[Resolution](with_lines.output) or { Resolution{} }
	if with_lines.exit_code != 0 || with_source.frames.len != resolved.frames.len
		|| with_source.frames[0].function != resolved.frames[0].function
		|| with_source.frames[0].object_address != resolved.frames[0].object_address {
		return error('source line report failed. See ${state}/symbolized-source.json')
	}
	location := with_source.frames[0].source or { return error('blocked fixture source missing') }
	if os.base(location.file) != 'guest.c.v' || location.line < 15 || location.line > 40 {
		return error('blocked fixture source is outside its function: ${location.file}:${location.line}')
	}
	for field, label in {
		1: 'stack'
		3: 'maps'
		6: 'ELF object'
	} {
		mut changed := inputs.clone()
		changed[field] = '0'.repeat(64)
		bad := command(symbolizer, changed, state + '/rejected-${field}.log')!
		if bad.exit_code != 1 || !bad.output.contains('${label} evidence does not match its SHA-256')
			|| bad.output.contains('"frames"') {
			return error('accepted a mismatched ${label} evidence digest')
		}
	}
	println('PASS native ${arch} PIE stack, maps, symbol lookup, DWARF ${dwarf_version} source and all digest mismatches')
}

fn main() {
	run() or {
		eprintln(err)
		exit(1)
	}
}
