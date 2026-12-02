// SPDX-License-Identifier: GPL-2.0-or-later
module main

import hwhost
import os

fn copy_executable(source string, destination string) ! {
	os.cp(source, destination)!
	os.chmod(destination, 0o755)!
}

fn run() ! {
	if os.args.len != 6 || os.args[1] !in ['aarch64', 'x86_64'] {
		return error('Usage: run ARCH KERNEL COLLECTOR INIT_OR_BUSYBOX NEW_STATE')
	}
	arch := os.args[1]
	kernel := os.real_path(os.args[2])
	collector := os.real_path(os.args[3])
	init_input := os.real_path(os.args[4])
	state := os.abs_path(os.args[5])
	for input in [kernel, collector, init_input] {
		if !os.is_file(input) { return error('missing boot input ${input}') }
	}
	root := hwhost.find_root(@FILE)!
	host := hwhost.find_host(root, arch, '')!
	os.mkdir(state, mode: 0o700)!
	extras := os.join_path(state, 'extras')
	for dir in ['bin', 'root', 'run', 'usr/sbin', 'var/log'] {
		os.mkdir_all(os.join_path(extras, dir))!
	}
	observer := hwhost.build_program(host, os.join_path(root, 'tests/security-events-boot/probe.v'),
		os.join_path(state, 'build'), 'vinix-session', ['tools/security-events'])!
	copy_executable(observer, os.join_path(extras, 'usr/sbin/vinix-session'))!
	copy_executable(collector, os.join_path(extras, 'usr/sbin/vinix-security-events'))!
	init := if arch == 'aarch64' {
		init_input
	} else {
		busybox := os.join_path(extras, 'bin/busybox')
		copy_executable(init_input, busybox)!
		loader := os.join_path(os.dir(os.dir(init_input)), 'lib/ld-musl-x86_64.so.1')
		if os.is_file(loader) {
			os.mkdir(os.join_path(extras, 'lib'))!
			copy_executable(os.real_path(loader), os.join_path(extras, 'lib/ld-musl-x86_64.so.1'))!
			os.symlink('ld-musl-x86_64.so.1', os.join_path(extras, 'lib/libc.musl-x86_64.so.1'))!
		}
		for applet in ['sh', 'rm', 'sleep'] {
			os.symlink('busybox', os.join_path(extras, 'bin', applet))!
		}
		os.join_path(root, 'build-support/init-amd64/desktop-init')
	}
	outcome := hwhost.run_scenario(host, hwhost.Scenario{
		name:     'audit-boot'
		arches:   [arch]
		required: ['Vinix: starting the desktop', 'HWTEST START audit-boot', 'HWTEST PASS audit-boot']
		ending:   .poweroff
	}, hwhost.Run{
		kernel:        kernel
		guest:         init
		extras:        extras
		state:         os.join_path(state, 'boot')
		timeout:       45
		keep:          true
		failures_only: true
	})
	println(hwhost.report(arch, outcome))
	if !outcome.passed { return error(outcome.reason) }
}

fn main() {
	run() or {
		eprintln(err)
		exit(1)
	}
}
