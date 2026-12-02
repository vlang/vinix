// SPDX-License-Identifier: GPL-2.0-or-later
module main

import hwhost
import json2
import os
import time
import tools.packages.pkgcore
import tools.sourcecommand

const repo_path = '/usr/share/fleet-repository'
const test_password = 'disposable QEMU fleet administrator'

fn checked(argv []string, environment map[string]string) !string {
	result := sourcecommand.capture(argv, environment, 60, 128 * 1024, unsafe { nil })!
	if result.status != 0 {
		return error('${argv[0]} returned ${result.status}: ${result.stderr}\n${result.stdout}')
	}
	return result.stdout
}

fn build_repository(arch string, state string, stage string) ! {
	seed := state + '/publisher.seed'
	public := pkgcore.keygen(seed)!
	defer { os.rm(seed) or {} }
	repository := stage + repo_path
	source := state + '/source'
	os.mkdir(source)!
	for id in ['fleet-baseline', 'fleet-common', 'fleet-editor'] {
		os.write_file(source + '/payload', '${id} payload\x00\xff\n')!
		manifest := state + '/${id}.json'
		os.write_file(manifest, json2.encode(pkgcore.Package{
			id:           id
			architecture: 'all'
			version:      '1.0.0'
			name:         id
			kind:         'data'
			license:      'MIT'
			dependencies: if id == 'fleet-editor' {
				[pkgcore.Dependency{id: 'fleet-common', minimum: '1.0.0'}]
			} else { []pkgcore.Dependency{} }
		}))!
		mut packed := pkgcore.pack(manifest, source, repository)!
		packed.close()
	}
	pkgcore.publish(repository, 'fleet-fixture', seed, 1, time.now().unix() + 86_400)!
	os.write_file(stage + '/etc/vinix-packages/config.json', json2.encode(pkgcore.Config{
		architecture: arch
		repositories: [pkgcore.Repository{
			id:         'fleet-fixture'
			url:        'file://${repo_path}'
			public_key: public
		}]
		policy:       pkgcore.Policy{ reserve_bytes: 0 }
	}) + '\n')!
}

fn stage_guest(host hwhost.Host, input string, state string, client_public string, with_directory bool) !(string, string) {
	stage := state + '/stage'
	for name in ['bin', 'etc/pam.d', 'etc/ssh', 'etc/vinix', 'etc/vinix-packages', 'home', 'lib',
		'root/fleet-fixture', 'run/user', 'usr/bin', 'usr/sbin', 'usr/lib/security', 'usr/lib/ssh',
		'usr/share/vinix/actions', 'var/empty', 'var/log/vinix'] {
		os.mkdir_all(stage + '/' + name)!
	}
	for name in ['bin/busybox', 'etc/passwd', 'etc/group', 'etc/shadow', 'usr/sbin/sshd.pam',
		'usr/lib/ssh/sshd-session.pam', 'usr/lib/libcrypto.so.3', 'usr/lib/libpam.so.0',
		'usr/lib/libz.so.1', 'usr/lib/security/pam_exec.so', 'usr/lib/security/pam_nologin.so',
		'usr/lib/security/pam_permit.so', 'lib/ld-musl-${host.arch}.so.1', 'etc/pam.d/vinix-sshd'] {
		os.cp(os.real_path(input + '/' + name), stage + '/' + name)!
	}
	os.symlink('/bin/busybox', stage + '/bin/sh')!
	os.symlink('sshd.pam', stage + '/usr/sbin/sshd')!
	os.symlink('ld-musl-${host.arch}.so.1', stage + '/lib/libc.musl-${host.arch}.so.1')!
	os.chmod(stage + '/etc/shadow', 0o600)!
	os.write_file(stage + '/etc/vinix/auth.conf', 'scrypt_ln = 10\n')!
	os.write_file(stage + '/etc/ssh/sshd_config', 'UsePAM yes\nPAMServiceName vinix-sshd\n' +
		'PasswordAuthentication no\nKbdInteractiveAuthentication no\nPermitRootLogin no\n' +
		'AllowUsers fleet-admin\nAllowTcpForwarding no\nAllowStreamLocalForwarding no\n' +
		'X11Forwarding no\nAllowAgentForwarding no\nSubsystem sftp internal-sftp\n')!
	os.cp(host.root + '/tools/accounts/actions/packages-change', stage + '/usr/share/vinix/actions/packages-change')!
	fixture := stage + '/root/fleet-fixture'
	os.chmod(fixture, 0o700)!
	os.write_file(fixture + '/password', test_password + '\n')!
	os.chmod(fixture + '/password', 0o600)!
	os.cp(client_public, fixture + '/client.pub')!
	build_repository(host.arch, state, stage)!
	build := state + '/build'
	for name in ['account', 'auth', 'authd'] {
		binary := hwhost.build_program_with_flags(host, host.root + '/tools/accounts/${name}.v', build,
			'vinix-${name}', ['.', 'tools/accounts'], ['-manualfree', '-enable-globals'])!
		directory := if name == 'auth' { 'bin' } else { 'sbin' }
		os.cp(binary, stage + '/usr/${directory}/vinix-${name}')!
	}
	if with_directory {
		binary := hwhost.build_program_with_flags(host, host.root + '/tools/accounts/admin.v', build,
			'vinix-admin', ['.', 'tools/accounts'], ['-manualfree', '-enable-globals'])!
		os.cp(binary, stage + '/usr/bin/vinix-admin')!
		os.cp(host.root + '/tools/accounts/actions/account-ssh-inventory', stage + '/usr/share/vinix/actions/account-ssh-inventory')!
	}
	package_binary := hwhost.build_program_with_flags(host, host.root + '/tools/packages/main.v', build,
		'vinix-package', ['.', 'tools/accounts'], ['-manualfree', '-enable-globals'])!
	os.cp(package_binary, stage + '/usr/bin/vinix-package')!
	guest := hwhost.build_program(host, host.root + '/tests/fleet/guest-qualification/guest', build,
		'init', ['.', 'tools/accounts'])!
	return stage, guest
}

struct Target {
	name  string
	port  int
	state string
	key   string
mut:
	child hwhost.Child
}

fn start_target(host hwhost.Host, name string, port int, state string, kernel string, stage string, guest string) !Target {
	os.mkdir(state, mode: 0o700)!
	key_file := state + '/ephemeral-host-key'
	checked(['ssh-keygen', '-q', '-t', 'ed25519', '-N', '', '-f', key_file], {})!
	defer { os.rm(key_file) or {} }
	key := os.read_file(key_file + '.pub')!.fields()
	if key.len < 2 || key[0] != 'ssh-ed25519' { return error('invalid fixture host key') }
	stage_key := stage + '/etc/ssh/ssh_host_fleet_key'
	os.cp(key_file, stage_key)!
	defer { os.rm(stage_key) or {} }
	os.chmod(stage_key, 0o600)!
	os.write_file(stage + '/root/fleet-fixture/host-name', name)!
	initramfs := hwhost.build_initramfs(guest, 'fleet-packaged-ssh', state, stage)!
	media := hwhost.boot_media(host, kernel, initramfs, '', state)!
	mut command := [host.qemu]
	if host.arch == 'aarch64' {
		command << ['-machine', 'virt,gic-version=3', '-device', 'ramfb']
	} else {
		command << ['-machine', 'q35,smm=off']
	}
	command << host.accelerator()
	command << ['-m', '512', '-smp', '2', '-nic', 'none', '-object',
		'rng-random,filename=/dev/urandom,id=fixture-rng', '-display', 'none', '-monitor', 'none',
		'-no-reboot', '-serial', 'file:${state}/serial.log']
	if host.arch == 'aarch64' {
		command << ['-device', 'virtio-rng-device,rng=fixture-rng', '-device',
			'virtio-net-device,netdev=fleet']
	} else {
		command << ['-device', 'virtio-rng-pci,rng=fixture-rng', '-device', 'e1000,netdev=fleet']
	}
	command << ['-netdev', 'user,id=fleet,restrict=on,hostfwd=tcp:127.0.0.1:${port}-10.0.2.15:22222']
	command << media
	os.write_file(state + '/qemu.argv.json', json2.encode(command) + '\n')!
	child := hwhost.start_child(command, {}, state + '/qemu.log')!
	return Target{ name: name, port: port, state: state, key: key[1], child: child }
}

fn (mut target Target) wait_serial(marker string, seconds int) !string {
	deadline := time.sys_mono_now() + seconds * time.second
	for time.sys_mono_now() < deadline && !hwhost.interrupted() {
		text := os.read_file(target.state + '/serial.log') or { '' }
		for line in text.split_into_lines() {
			if line.trim_space().starts_with(marker) { return line.trim_space() }
		}
		if target.child.poll() || text.contains('HWTEST FAIL fleet-packaged-ssh') { break }
		time.sleep(100 * time.millisecond)
	}
	serial := os.read_file(target.state + '/serial.log') or { '' }
	qemu := os.read_file(target.state + '/qemu.log') or { '' }
	return error('${target.name} did not reach ${marker}:\n${serial.all_after_last('Limine: ')}\n${qemu}')
}
