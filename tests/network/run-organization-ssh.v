// SPDX-License-Identifier: GPL-2.0-or-later
module main

import hwhost
import os

fn build(host hwhost.Host, source string, output string, modules []string, log string) ! {
	arch := if host.arch == 'aarch64' { 'arm64' } else { 'amd64' }
	c_source := output + '.c'
	lookup := ['@vlib', '@vmodules', ...modules].join('|')
	hwhost.run_tool([host.v, '-os', 'linux', '-arch', arch, '-gc', 'none', '-manualfree',
		'-enable-globals', '-d', 'glibc', '-d', 'no_backtrace', '-d', 'no_segfault_handler', '-path',
		lookup, '-o', c_source, source], map[string]string{}, log, 120)!
	runtime := os.dir(os.real_path(host.v)) + '/vlib/os/execute_capture_nix.c'
	mut inputs := [c_source]
	if os.is_file(runtime) {
		inputs << runtime
	}
	compiler := os.getenv_opt(if arch == 'arm64' { 'CC_AARCH64' } else { 'CC_AMD64' }) or {
		host.arch + '-linux-musl-gcc'
	}
	hwhost.run_tool([compiler, '-static', '-O1', '-w', '-Wno-error=incompatible-pointer-types',
		'-D_GNU_SOURCE', ...inputs, '-lm', '-lpthread', '-o', output], map[string]string{}, log,
		120)!
}

fn run() ! {
	if os.args.len != 6 || os.args[1] !in ['aarch64', 'x86_64'] {
		return error('usage: run-organization-ssh aarch64|x86_64 KERNEL ALPINE_MINIROOTFS NETWORK_STAGE NEW_STATE_DIR')
	}
	repository := os.dir(os.dir(os.dir(@FILE)))
	arch := os.args[1]
	kernel := os.abs_path(os.args[2])
	alpine := os.abs_path(os.args[3])
	network := os.abs_path(os.args[4])
	state := os.abs_path(os.args[5])
	host := hwhost.find_host(repository, arch, '')!
	if !os.is_file(kernel) || !os.is_file(alpine) || !os.is_executable(network + '/usr/sbin/sshd') {
		return error('supply a kernel, Alpine minirootfs and staged Vinix network tools')
	}
	os.mkdir(state, mode: 0o700)!
	stage := state + '/stage'
	os.mkdir(stage)!
	hwhost.run_tool(['tar', '-xf', alpine, '-C', stage], {
		'COPYFILE_DISABLE': '1'
	},
		state + '/prepare.log', 120)!
	hwhost.run_tool(['cp', '-Rp', network + '/.', stage], map[string]string{}, state +
		'/prepare.log', 120)!
	// hwhost installs the test at /sbin/init. Alpine provides a BusyBox
	// symlink there, which must be removed before copying the test.
	os.rm(stage + '/sbin/init')!
	os.chmod(stage + '/etc/shadow', 0o600)!
	os.cp(repository + '/build-support/sshd/vinix.conf',
		stage + '/etc/ssh/sshd_config.d/90-vinix.conf')!
	os.cp(repository + '/build-support/sshd/vinix-sshd.pam', stage + '/etc/pam.d/vinix-sshd')!
	for tool in ['account', 'auth'] {
		executable := state + '/vinix-' + tool
		build(host, repository + '/tools/accounts/' + tool + '.v', executable,
			[repository, repository + '/tools/accounts'], state + '/build.log')!
		destination := if tool == 'account' { '/usr/sbin/' } else { '/usr/bin/' }
		os.cp(executable, stage + destination + 'vinix-' + tool)!
	}
	guest := state + '/sshd-organization-smoke'
	build(host, repository + '/tests/network/sshd-organization-smoke.v', guest, [], state +
		'/build.log')!
	outcome := hwhost.run_scenario(host, hwhost.Scenario{
		name:      'organization-ssh'
		about:     'Organization SSH certificate enrollment and login'
		arches:    [arch]
		required:  ['VINIX ORGANIZATION SSH: PASS']
		forbidden: ['VINIX ORGANIZATION SSH: FAIL']
		ending:    .running
	}, hwhost.Run{
		kernel:  kernel
		guest:   guest
		extras:  stage
		state:   state + '/boot'
		timeout: 180
	})
	if !outcome.passed {
		return error('${outcome.reason}\nSee ${outcome.state}')
	}
	println('VINIX ORGANIZATION SSH: PASS (${arch})')
	println('Evidence: ${outcome.state}')
}

fn main() {
	run() or {
		eprintln(err)
		exit(1)
	}
}
