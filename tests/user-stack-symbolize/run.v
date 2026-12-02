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
	pid    int
	tid    int
	frames []ResolvedFrame
}

struct CrashResolution {
	version        int
	pid            int
	signal         int
	accounting_id  string
	uptime_ms      u64
	crashes_sha256 string
	maps_sha256    string
	frames         []ResolvedFrame
}

struct ResolvedSample {
	elapsed_ms i64
	status     string
	frames     []ResolvedFrame
}

struct ObservationResolution {
	version            int
	pid                int
	tid                int
	observation_sha256 string
	maps_sha256        string
	samples            []ResolvedSample
}

struct ProfileGroup {
	count  int
	frames []ResolvedFrame
}

struct ProfileLocationCount {
	location  ResolvedFrame
	inclusive int
	leaf      int
}

struct ProfileResolution {
	version            int
	pid                int
	tid                int
	observation_sha256 string
	maps_sha256        string
	total_samples      int
	sampled            int
	running            int
	unavailable        int
	stacks             []ProfileGroup
	locations          []ProfileLocationCount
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
		about:     'offline symbolization of blocked and faulting PIE stacks captured in Vinix'
		arches:    [arch]
		required:  ['HWTEST START user-stack-symbolize', 'HWTEST PASS user-stack-symbolize']
		forbidden: ['HWTEST FAIL user-stack-symbolize']
		ending:    .running
	}, hwhost.Run{ kernel: kernel, guest: actor, extras: stage, state: state + '/boot', timeout: 60 })
	if !outcome.passed { return error('${outcome.reason}\n${outcome.tail.join('\n')}') }
	serial := os.read_file(outcome.state + '/serial.log')!
	stack := payload(serial, 'STACK')!
	maps := payload(serial, 'MAPS')!
	observation := payload(serial, 'OBSERVATION')!
	crashes := payload(serial, 'CRASHES')!
	crash_id := payload(serial, 'CRASH_ID')!
	os.write_file_array(state + '/stack.json', stack)!
	os.write_file_array(state + '/maps', maps)!
	os.write_file_array(state + '/observation.json', observation)!
	os.write_file_array(state + '/crashes.json', crashes)!
	os.write_file_array(state + '/crash-id', crash_id)!
	stack_pin := sha256.sum(stack).hex()
	maps_pin := sha256.sum(maps).hex()
	elf_pin := sha256.sum(elf).hex()
	observation_pin := sha256.sum(observation).hex()
	crashes_pin := sha256.sum(crashes).hex()
	os.write_file(state + '/SHA256SUMS', '${stack_pin}  stack.json\n${maps_pin}  maps\n${elf_pin}  fixture.elf\n${observation_pin}  observation.json\n${crashes_pin}  crashes.json\n${sha256.sum(crash_id).hex()}  crash-id\n')!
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
	if os.base(location.file) != 'guest.c.v' || location.line < 15 || location.line > 44 {
		return error('blocked fixture source is outside its function: ${location.file}:${location.line}')
	}
	mut observed_inputs := ['--observation', '--source-lines', state + '/observation.json',
		observation_pin, ...inputs[2..]]
	observed := command(symbolizer, observed_inputs, state + '/symbolized-observation.json')!
	resolved_observation := json2.decode[ObservationResolution](observed.output) or { ObservationResolution{} }
	if observed.exit_code != 0 || resolved_observation.version != 1
		|| resolved_observation.pid != resolved.pid || resolved_observation.tid != resolved.tid
		|| resolved_observation.observation_sha256 != observation_pin || resolved_observation.maps_sha256 != maps_pin
		|| resolved_observation.samples.len != 2
		|| resolved_observation.samples[0].elapsed_ms < 0
		|| resolved_observation.samples[1].elapsed_ms <= resolved_observation.samples[0].elapsed_ms {
		return error('unexpected observation report. See ${state}/symbolized-observation.json')
	}
	for sample in resolved_observation.samples {
		if sample.status != 'sampled' || sample.frames != with_source.frames {
			return error('observed stack disagrees with the standalone stack')
		}
	}
	profile_inputs := ['--profile', ...observed_inputs[1..]]
	profile := command(symbolizer, profile_inputs, state + '/stack-profile.json')!
	grouped := json2.decode[ProfileResolution](profile.output) or { ProfileResolution{} }
	if profile.exit_code != 0 || grouped.version != 1 || grouped.pid != resolved.pid
		|| grouped.tid != resolved.tid || grouped.observation_sha256 != observation_pin || grouped.maps_sha256 != maps_pin
		|| grouped.total_samples != 2 || grouped.sampled != 2 || grouped.running != 0 || grouped.unavailable != 0
		|| grouped.stacks.len != 1 || grouped.stacks[0].count != 2
		|| grouped.stacks[0].frames.len != with_source.frames.len || grouped.locations.len == 0 {
		return error('unexpected stack profile. See ${state}/stack-profile.json')
	}
	leaf := grouped.stacks[0].frames[0]
	leaf_source := leaf.source or { return error('stack profile lost the observed source location') }
	if leaf.function != 'stack_fixture_block' || leaf_source != location
		|| grouped.locations[0].location != leaf || grouped.locations[0].leaf != 2
		|| grouped.locations[0].inclusive != 2 {
		return error('stack profile did not preserve the observed leaf')
	}
	check_crash(symbolizer, state, arch, resolved.pid, crash_id.bytestr(), crashes_pin, inputs[2..])!
	observed_inputs[3] = '0'.repeat(64)
	bad_observation := command(symbolizer, observed_inputs, state + '/rejected-observation.log')!
	if bad_observation.exit_code != 1 || !bad_observation.output.contains('observation evidence does not match its SHA-256')
		|| bad_observation.output.contains('"samples"') {
		return error('accepted a mismatched observation evidence digest')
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
	println('PASS native ${arch} blocked and faulting PIE stacks, observation, profile, DWARF ${dwarf_version} and digest mismatches')
}

fn check_crash(symbolizer string, state string, arch string, pid int, accounting_id string, crashes_pin string, inputs []string) ! {
	mut args := ['--crash', accounting_id, '--source-lines', state + '/crashes.json', crashes_pin, ...inputs]
	result := command(symbolizer, args, state + '/symbolized-crash.json')!
	crash := json2.decode[CrashResolution](result.output) or { CrashResolution{} }
	signal := if arch == 'aarch64' { 5 } else { 4 }
	if result.exit_code != 0 || crash.version != 1 || crash.pid != pid || crash.signal != signal
		|| crash.accounting_id != accounting_id || crash.uptime_ms == 0
		|| crash.crashes_sha256 != crashes_pin || crash.maps_sha256 != inputs[1]
		|| crash.frames.len == 0 || crash.frames[0].status != 'symbolized'
		|| crash.frames[0].function != 'stack_fixture_crash'
		|| crash.frames[0].object_address == crash.frames[0].address {
		return error('unexpected crash report. See ${state}/symbolized-crash.json')
	}
	location := crash.frames[0].source or { return error('faulting fixture source missing') }
	source := os.read_file(os.dir(@FILE) + '/guest.c.v')!.split_into_lines()
	instruction := if arch == 'aarch64' { 'brk 0' } else { 'ud2' }
	if os.base(location.file) != 'guest.c.v' || location.line <= 0 || location.line > source.len
		|| !source[location.line - 1].contains(instruction) {
		return error('crash source missed the faulting instruction: ${location.file}:${location.line}')
	}
	args[4] = '0'.repeat(64)
	bad := command(symbolizer, args, state + '/rejected-crashes.log')!
	if bad.exit_code != 1 || !bad.output.contains('crashes evidence does not match its SHA-256')
		|| bad.output.contains('"frames"') {
		return error('accepted a mismatched crashes evidence digest')
	}
}

fn main() {
	run() or {
		eprintln(err)
		exit(1)
	}
}
