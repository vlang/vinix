// SPDX-License-Identifier: GPL-2.0-or-later
module main

import hwhost
import os

fn checked(argv []string, log string) ! {
	result := os.exec(argv)
	os.write_file(log, result.output)!
	if result.exit_code != 0 { return error('${argv[0]} failed. See ${log}') }
}

fn run() ! {
	if os.args.len != 4 { return error('usage: run.v KERNEL CRUN_OVERLAY FRESH_STATE') }
	arch := os.getenv_opt('VINIX_OCI_ARCH') or { 'aarch64' }
	if arch !in ['aarch64', 'x86_64'] { return error('VINIX_OCI_ARCH must be aarch64 or x86_64') }
	kernel := os.real_path(os.args[1])
	overlay := os.real_path(os.args[2])
	if !os.is_file(kernel) || !os.is_file(overlay + '/usr/bin/crun')
		|| !os.is_file(overlay + '/lib/ld-musl-${arch}.so.1') || os.exists(overlay + '/oci')
		|| os.is_link(overlay + '/oci') {
		return error('expected a ${arch} kernel and a prepared crun runtime overlay')
	}
	root := hwhost.find_root(@FILE)!
	host := hwhost.find_host(root, arch, '')!
	state := os.abs_path(os.args[3])
	os.mkdir(state, mode: 0o700)!
	source := os.join_path(root, 'tests/development/oci')
	generated := state + '/init.c'
	init := state + '/init'
	v_arch := if arch == 'aarch64' { 'arm64' } else { 'amd64' }
	checked([host.v, '-os', 'linux', '-arch', v_arch, '-gc', 'none', '-d', 'no_backtrace',
		'-d', 'no_segfault_handler', '-o', generated, source + '/guest.v'], state + '/generate.log')!
	compiler := os.getenv_opt('OCI_${arch.to_upper()}_CC') or { '${arch}-linux-musl-gcc' }
	mut link := [compiler, '-static', '-O1', '-fpermissive', '-D_GNU_SOURCE', '-w', '-o', init, generated]
	runtime := os.dir(os.real_path(host.v)) + '/vlib/os/execute_capture_nix.c'
	if os.is_file(runtime) { link << runtime }
	link << ['-lm', '-lpthread']
	checked(link, state + '/link.log')!
	stage := state + '/stage'
	os.mkdir(stage)!
	checked(['cp', '-Rp', overlay + '/.', stage], state + '/prepare.log')!
	bundle := stage + '/oci/bundle'
	for directory in [bundle + '/rootfs/proc', bundle + '/rootfs/dev', stage + '/oci/state'] {
		os.mkdir_all(directory)!
	}
	os.cp(source + '/config.json', bundle + '/config.json')!
	os.cp(init, bundle + '/rootfs/probe')!
	os.chmod(bundle + '/rootfs/probe', 0o755)!
	outcome := hwhost.run_scenario(host, hwhost.Scenario{
		name: 'oci-crun'
		about: 'rootful offline crun lifecycle and container isolation'
		arches: [arch]
		qemu: ['-nic', 'none']
		required: ['HWTEST START oci-crun', 'OCI PROBE PASS', 'OCI LIFECYCLE PASS', 'HWTEST END oci-crun']
		forbidden: ['OCI LIFECYCLE FAIL', 'OCI PROBE FAIL', 'KERNEL PANIC', 'FATAL EXCEPTION']
		ending: .running
	}, hwhost.Run{
		kernel: kernel
		guest: init
		extras: stage
		state: state + '/vinix'
		timeout: 90
		memory_mib: if arch == 'x86_64' { 2048 } else { 1024 }
		keep: true
	})
	println(outcome.tail.join('\n'))
	if !outcome.passed { return error(outcome.reason) }
}

fn main() {
	run() or { eprintln(err); exit(1) }
}
