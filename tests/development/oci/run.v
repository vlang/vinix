// SPDX-License-Identifier: GPL-2.0-or-later
module main

import hwhost
import os

fn checked(argv []string, log string) ! {
	result := os.exec(argv)
	os.write_file(log, result.output)!
	if result.exit_code != 0 { return error('${argv[0]} failed. See ${log}') }
}

fn enabled(name string) !bool {
	option := os.getenv(name)
	if option !in ['', '0', '1'] { return error('${name} must be 0 or 1') }
	return option == '1'
}

fn run() ! {
	if os.args.len != 4 { return error('usage: run.v KERNEL CRUN_OVERLAY FRESH_STATE') }
	arch := os.getenv_opt('VINIX_OCI_ARCH') or { 'aarch64' }
	if arch !in ['aarch64', 'x86_64'] { return error('VINIX_OCI_ARCH must be aarch64 or x86_64') }
	rootless := enabled('VINIX_OCI_ROOTLESS')!
	pids := enabled('VINIX_OCI_PIDS')!
	memory := enabled('VINIX_OCI_MEMORY')!
	cpu := enabled('VINIX_OCI_CPU')!
	namespaces := enabled('VINIX_OCI_NAMESPACES')!
	if rootless && pids { return error('VINIX_OCI_PIDS requires the rootful fixture') }
	if memory && (rootless || pids) { return error('VINIX_OCI_MEMORY cannot be combined with VINIX_OCI_ROOTLESS or VINIX_OCI_PIDS') }
	if cpu && (rootless || pids || memory) { return error('VINIX_OCI_CPU cannot be combined with another OCI profile') }
	if namespaces && (rootless || pids || memory || cpu) { return error('VINIX_OCI_NAMESPACES cannot be combined with another OCI profile') }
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
	mut compile := [host.v, '-os', 'linux', '-arch', v_arch, '-gc', 'none', '-d', 'no_backtrace',
		'-d', 'no_segfault_handler']
	if rootless { compile << ['-d', 'oci_rootless'] }
	if pids { compile << ['-d', 'oci_pids'] }
	if memory { compile << ['-d', 'oci_memory'] }
	if cpu { compile << ['-d', 'oci_cpu'] }
	if namespaces { compile << ['-d', 'oci_namespaces'] }
	compile << ['-o', generated, source + '/guest.v']
	checked(compile, state + '/generate.log')!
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
	if memory || cpu { os.mkdir_all(bundle + '/rootfs/sys/fs/cgroup')! }
	config := if rootless {
		'rootless-config.json'
	} else if pids {
		'pids-config.json'
	} else if memory {
		'memory-config.json'
	} else if cpu {
		'cpu-config.json'
	} else {
		'config.json'
	}
	os.cp(source + '/' + config, bundle + '/config.json')!
	os.cp(init, bundle + '/rootfs/probe')!
	os.chmod(bundle + '/rootfs/probe', 0o755)!
	mut required := ['HWTEST START oci-crun', 'OCI PROBE PASS', 'OCI LIFECYCLE PASS', 'HWTEST END oci-crun']
	if pids { required << ['OCI PIDS CREATED PASS', 'OCI PIDS PASS', 'OCI PIDS CLEANUP PASS'] }
	if memory { required << ['OCI MEMORY CREATED PASS', 'OCI MEMORY PASS', 'OCI MEMORY CLEANUP PASS'] }
	if cpu { required << ['OCI CPU CREATED PASS', 'OCI CPU PASS', 'OCI CPU CLEANUP PASS'] }
	if namespaces { required << ['OCI NETWORK NAMESPACE PASS', 'OCI IPC NAMESPACE PASS', 'OCI NAMESPACES OUTER PASS'] }
	if rootless {
		etc := stage + '/etc'
		os.mkdir_all(etc)!
		if os.is_link(etc) || os.is_link(etc + '/passwd') || os.is_link(etc + '/group') {
			return error('rootless fixture account paths must be direct')
		}
		os.write_file(etc + '/passwd', 'root:x:0:0:root:/root:/bin/false\ndeveloper:x:1000:1000:Developer:/oci:/bin/false\n')!
		os.write_file(etc + '/group', 'root:x:0:\ndeveloper:x:1000:\n')!
		required << ['OCI ROOTLESS HOST uid=1000 euid=1000 gid=1000 egid=1000', 'OCI ROOTLESS MAPS PASS']
	}
	outcome := hwhost.run_scenario(host, hwhost.Scenario{
		name: 'oci-crun'
		about: 'offline crun lifecycle and container isolation'
		arches: [arch]
		qemu: ['-nic', 'none']
		required: required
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
