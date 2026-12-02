// SPDX-License-Identifier: GPL-2.0-or-later
module main

import hwhost
import os
import time
import tools.sourcecommand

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

fn stage_workstation_certificates(issuer string, stage string, log string) ! {
	work := sourcecommand.temporary('v-ssh-issuer-fixture')!
	defer { os.rmdir_all(work) or {} }
	mut environment := os.environ()
	ca := work + '/ca'
	subject := work + '/subject'
	for key in [ca, subject] {
		hwhost.run_tool(['ssh-keygen', '-q', '-t', 'ed25519', '-N', '', '-f', key], environment, log, 15)!
	}
	keygen := os.find_abs_path_of_executable('ssh-keygen')!
	listing := sourcecommand.capture([keygen, '-lf', ca + '.pub'], environment, 15, 4096, unsafe { nil })!
	fields := listing.stdout.fields()
	if listing.status != 0 || fields.len < 2 || !fields[1].starts_with('SHA256:') {
		return error('could not read the workstation fixture CA fingerprint')
	}
	socket := work + '/agent.sock'
	mut agent := hwhost.start_child(['ssh-agent', '-D', '-a', socket], environment, log)!
	defer { agent.stop() }
	for _ in 0 .. 30 {
		if os.exists(socket) || agent.poll() { break }
		time.sleep(100 * time.millisecond)
	}
	environment['SSH_AUTH_SOCK'] = socket
	hwhost.run_tool(['ssh-add', ca], environment, log, 15)!
	destination := stage + '/root/workstation-issuer'
	os.mkdir(destination, mode: 0o700)!
	os.cp(ca + '.pub', destination + '/authority.pub')!
	os.cp(subject, destination + '/subject')!
	os.chmod(destination + '/subject', 0o600)!
	for index, name in ['initial', 'renewed'] {
		hwhost.run_tool([issuer, ca + '.pub', fields[1], 'org-user@example.org', (51 + index).str(), '60',
			subject + '.pub', destination + '/' + name + '.pub'], environment, log, 45)!
	}
}

fn run() ! {
	if os.args.len !in [6, 7]! || os.args[1] !in ['aarch64', 'x86_64'] {
		return error('usage: run-organization-ssh aarch64|x86_64 KERNEL ALPINE_MINIROOTFS NETWORK_STAGE NEW_STATE_DIR [VINIX_SSH_ISSUE]')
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
	mut required := ['VINIX ORGANIZATION SSH: PASS', 'VINIX REVIEWED SSH RECONCILIATION: PASS',
		'VINIX HOST SSH BATCH SNAPSHOT: PASS', 'VINIX HOST SSH AUTHORITY INVENTORY: PASS']
	if os.args.len == 7 {
		issuer := os.abs_path(os.args[6])
		if !os.is_executable(issuer) { return error('supply the compiled vinix-ssh-issue command') }
		stage_workstation_certificates(issuer, stage, state + '/issuer.log')!
		required << 'VINIX WORKSTATION SSH ISSUER: PASS'
	}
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
		required:  required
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
