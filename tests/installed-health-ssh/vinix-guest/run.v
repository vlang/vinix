// SPDX-License-Identifier: GPL-2.0-or-later
module main

import crypto.rand
import desktop.diagnosticlog
import hwhost
import json2
import net
import os
import time
import tools.fleet.fleetcore
import tools.sourcecommand

const owner = 'desktop-owner'
const reader = 'desktop-reader'
const home = '/home/' + owner

struct Probe {
	ssh         string
	work        string
	pins        string
	target      fleetcore.Host
	environment map[string]string
}

struct Sample {
	requested_ms u64
	received_ms  u64
	receipt      diagnosticlog.DesktopHealthReceipt
}

fn checked(argv []string, environment map[string]string) !string {
	result := sourcecommand.capture(argv, environment, 30, 16 * 1024, hwhost.interrupted)!
	if result.status != 0 {
		return error('${argv[0]} failed (${result.status}): ${result.stderr}')
	}
	return result.stdout
}

fn prepare(host hwhost.Host, work string, input string, client string) !(string, string) {
	stage := work + '/stage'
	for directory in ['bin', 'etc/pam.d', 'etc/ssh', 'etc/vinix', 'home', 'lib', 'root/ssh-health-fixture',
		'run/user', 'usr/bin', 'usr/sbin', 'usr/lib/security', 'usr/lib/ssh', 'var/empty'] {
		os.mkdir_all(stage + '/' + directory)!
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
	os.write_file(stage + '/etc/ssh/sshd_config', 'UsePAM yes\nPAMServiceName vinix-sshd\n'
		+ 'PasswordAuthentication no\nKbdInteractiveAuthentication no\nPermitRootLogin no\n'
		+ 'AllowUsers ${owner} ${reader}\nAllowTcpForwarding no\nAllowStreamLocalForwarding no\n'
		+ 'X11Forwarding no\nAllowAgentForwarding no\n')!
	private := stage + '/root/ssh-health-fixture'
	os.chmod(private, 0o700)!
	os.cp(client + '.pub', private + '/client.pub')!
	os.write_file(private + '/password', 'disposable guest SSH health fixture\n')!
	os.chmod(private + '/password', 0o600)!
	for program, dest in {'tools/accounts/account.v': 'usr/sbin/vinix-account',
		'tools/accounts/auth.v': 'usr/bin/vinix-auth', 'tools/accounts/admin.v': 'usr/bin/vinix-admin',
		'desktop/services/session': 'usr/bin/vinix-session'} {
		binary := hwhost.build_program_with_flags(host, host.root + '/' + program,
			work + '/build/' + os.base(dest), os.base(dest), ['.', 'tools/accounts'],
			['-manualfree', '-enable-globals'])!
		os.cp(binary, stage + '/' + dest)!
	}
	guest := hwhost.build_program_with_flags(host,
		host.root + '/tests/installed-health-ssh/vinix-guest/guest', work + '/build/guest',
		'init', ['.'], ['-enable-globals'])!
	return stage, guest
}

fn port_number() !int {
	mut listener := net.listen_tcp(.ip, '127.0.0.1:0')!
	defer { listener.close() or {} }
	return int(listener.addr()!.port()!)
}

fn boot_guest(host hwhost.Host, kernel string, work string, stage string, guest string,
	host_key string, port int) !hwhost.Child {
	key := stage + '/etc/ssh/ssh_host_health_key'
	os.cp(host_key, key)!
	os.chmod(key, 0o600)!
	defer { os.rm(key) or {} }
	initramfs := hwhost.build_initramfs(guest, 'installed-health-ssh-guest', work, stage)!
	media := hwhost.boot_media(host, kernel, initramfs, '', work)!
	mut argv := [host.qemu]
	if host.arch == 'aarch64' {
		argv << ['-machine', 'virt,gic-version=3', '-device', 'ramfb']
	} else {
		argv << ['-machine', 'q35,smm=off']
	}
	argv << host.accelerator()
	argv << ['-m', '512', '-smp', '2', '-nic', 'none', '-object',
		'rng-random,filename=/dev/urandom,id=fixture-rng', '-display', 'none', '-monitor',
		'none', '-no-reboot', '-serial', 'file:${work}/serial.log']
	if host.arch == 'aarch64' {
		argv << ['-device', 'virtio-rng-device,rng=fixture-rng', '-device',
			'virtio-net-device,netdev=ssh']
	} else {
		argv << ['-device', 'virtio-rng-pci,rng=fixture-rng', '-device', 'e1000,netdev=ssh']
	}
	argv << ['-netdev', 'user,id=ssh,restrict=on,hostfwd=tcp:127.0.0.1:${port}-10.0.2.15:22222']
	argv << media
	os.write_file(work + '/qemu.argv.json', json2.encode(argv) + '\n')!
	return hwhost.start_child(argv, {}, work + '/qemu.log')
}

fn await_serial(work string, mut guest hwhost.Child, prefix string, seconds int) !string {
	deadline := time.sys_mono_now() + seconds * time.second
	for time.sys_mono_now() < deadline && !hwhost.interrupted() {
		serial := os.read_file(work + '/serial.log') or { '' }
		for line in serial.split_into_lines() {
			if line.starts_with(prefix) { return line }
		}
		if guest.poll() || serial.contains('HWTEST FAIL installed-health-ssh-guest')
			|| serial.contains('SSH HEALTH WORKER FAIL') {
			break
		}
		time.sleep(30 * time.millisecond)
	}
	return error('guest did not reach ${prefix}. See ${work}/serial.log and qemu.log')
}

fn (p &Probe) remote(label string, account string, command []string) !sourcecommand.Output {
	target := fleetcore.Host{ ...p.target, user: account }
	argv := fleetcore.ssh_arguments(p.ssh, p.pins, target, .disabled, command)
	result := sourcecommand.capture(argv, p.environment, 10, 4096, hwhost.interrupted)!
	mut log := os.open_append(p.work + '/ssh.log')!
	defer { log.close() }
	log.writeln('${label}: exit ${result.status}\n${result.stdout}${result.stderr}')!
	return result
}

fn (p &Probe) login(account string, uid string) ! {
	deadline := time.sys_mono_now() + 35 * time.second
	for time.sys_mono_now() < deadline && !hwhost.interrupted() {
		result := p.remote(account + ' login', account, ['/bin/busybox', 'id', '-u'])!
		if result.status == 0 && result.stdout.trim_space() == uid { return }
		if result.status != 255 || !['Connection refused', 'Connection reset', 'Connection closed',
			'timed out'].any(result.stderr.contains(it)) {
			return error('unexpected SSH identity for ${account}: ${result.stdout}${result.stderr}')
		}
		time.sleep(100 * time.millisecond)
	}
	return error('packaged SSH listener was unavailable')
}

fn (p &Probe) toggle(marker string) ! {
	result := p.remote(marker, owner, ['/bin/busybox', 'touch', home + '/' + marker])!
	if result.status != 0 { return error('cannot set ${marker} through the desktop SSH account') }
}

fn (p &Probe) receipt(label string, account string, boot_id string, state string) !Sample {
	challenge := rand.bytes(32)!.hex()
	requested := time.sys_mono_now()
	result := p.remote(label, account, ['/usr/bin/vinix-admin', 'diagnostics',
		'desktop-health-receipt', challenge])!
	received := time.sys_mono_now()
	status := if state == 'responsive' { 0 } else { 1 }
	if result.status != status || result.stderr != '' || result.stdout.split_into_lines().len != 1 {
		return error('${label}: expected receipt and exit ${status}, got ${result.status}: ${result.stdout}${result.stderr}')
	}
	reply := json2.decode[diagnosticlog.DesktopHealthReceipt](result.stdout)!
	if reply != diagnosticlog.DesktopHealthReceipt{1, challenge, boot_id, state} {
		return error('${label}: receipt state, challenge or boot UUID differed')
	}
	return Sample{requested / u64(time.millisecond), received / u64(time.millisecond), reply}
}

fn (p &Probe) qualify(mut guest hwhost.Child) ! {
	boot := await_serial(p.work, mut guest, 'SSH HEALTH BOOT ', 70)!.fields()
	if boot.len != 6 || !diagnosticlog.valid_boot_id(boot[3]) || boot[4].int() < 1000
		|| boot[5].int() < 1000 || boot[4] == boot[5] {
		return error('invalid kernel boot identity or ordinary fixture accounts')
	}
	boot_id := boot[3]
	await_serial(p.work, mut guest, 'Server listening on 0.0.0.0 port 22222.', 10)!
	p.login(owner, boot[4])!
	p.login(reader, boot[5])!
	proc := p.remote('kernel boot UUID', owner, ['/bin/busybox', 'cat', '/proc/sys/kernel/random/boot_id'])!
	if proc.status != 0 || proc.stdout.trim_space() != boot_id { return error('guest boot UUID differed over SSH') }
	p.receipt('absent broker', owner, boot_id, 'unavailable')!
	p.toggle('start')!
	await_serial(p.work, mut guest, 'SSH HEALTH BROKER READY', 10)!
	p.receipt('starting broker', owner, boot_id, 'starting')!
	p.toggle('poll')!
	await_serial(p.work, mut guest, 'SSH HEALTH POLLING', 10)!
	p.receipt('responsive desktop', owner, boot_id, 'responsive')!
	p.receipt('other UID', reader, boot_id, 'unavailable')!
	p.toggle('pause')!
	await_serial(p.work, mut guest, 'SSH HEALTH PAUSED', 10)!
	time.sleep(5200 * time.millisecond)
	untrusted := p.remote('public control refusal', owner,
		['/usr/bin/vinix-session', '--session-control', 'take'])!
	if untrusted.status != 1 || untrusted.stdout != '' {
		return error('public SSH caller unexpectedly polled through the private endpoint')
	}
	p.receipt('stalled desktop', owner, boot_id, 'stalled')!
	p.toggle('resume')!
	await_serial(p.work, mut guest, 'SSH HEALTH RESUMED', 10)!
	mut samples := []Sample{cap: 3}
	for index in 0 .. 3 {
		if index > 0 { time.sleep(3 * time.second) }
		sample := p.receipt('recovered desktop ${index + 1}', owner, boot_id, 'responsive')!
		if samples.any(it.receipt.challenge == sample.receipt.challenge)
			|| (index > 0 && sample.requested_ms < samples.last().received_ms + 3000) {
			return error('recovery requires distinct challenges and three seconds between probes')
		}
		samples << sample
	}
	os.write_file(p.work + '/recovered.json', json2.encode(samples) + '\n')!
	invalid := p.remote('invalid challenge refusal', owner,
		['/usr/bin/vinix-admin', 'diagnostics', 'desktop-health-receipt', 'invalid'])!
	if invalid.status != 2 || invalid.stdout != '' || !invalid.stderr.contains('health challenge') {
		return error('guest accepted a malformed health challenge')
	}
	p.toggle('shutdown')!
	await_serial(p.work, mut guest, 'SSH HEALTH BROKER STOPPED', 10)!
	p.receipt('stopped broker', owner, boot_id, 'unavailable')!
	p.toggle('finish')!
	await_serial(p.work, mut guest, 'HWTEST PASS installed-health-ssh-guest', 10)!
}

fn run() ! {
	if os.args.len != 5 || os.args[1] !in ['aarch64', 'x86_64'] {
		return error('usage: vinix-guest-health ARCH KERNEL PACKAGED_NETWORK_ROOT NEW_STATE_DIR')
	}
	hwhost.watch_interrupts()
	host := hwhost.find_host(hwhost.find_root(@FILE)!, os.args[1], '')!
	kernel, input, work := os.abs_path(os.args[2]), os.abs_path(os.args[3]), os.abs_path(os.args[4])
	os.mkdir(work, mode: 0o700)!
	tmp := sourcecommand.temporary('vgh')!
	defer { os.rmdir_all(tmp) or {} }
	client, host_key := tmp + '/client', tmp + '/host'
	for key in [client, host_key] {
		checked(['ssh-keygen', '-q', '-t', 'ed25519', '-N', '', '-f', key], os.environ())!
	}
	stage, binary := prepare(host, work, input, client)!
	socket := tmp + '/agent.sock'
	mut agent := hwhost.start_child(['ssh-agent', '-D', '-a', socket], {}, work + '/agent.log')!
	defer { agent.stop() }
	for _ in 0 .. 30 {
		if os.exists(socket) || agent.poll() { break }
		time.sleep(60 * time.millisecond)
	}
	mut env := os.environ()
	env['SSH_AUTH_SOCK'] = socket
	checked(['ssh-add', client], env)!
	os.rm(client)!
	port := port_number()!
	public := os.read_file(host_key + '.pub')!.fields()
	if public.len < 2 || public[0] != 'ssh-ed25519' { return error('invalid fixture host key') }
	target := fleetcore.parse_host(['desktop', '127.0.0.1', port.str(), owner, public[1],
		home + '/approved.json'])!
	os.write_file(work + '/inventory.tsv', target.row() + '\n')!
	pins := fleetcore.ssh_pins(work, [target])!
	mut guest := boot_guest(host, kernel, work, stage, binary, host_key, port)!
	defer { guest.stop() }
	probe := Probe{os.find_abs_path_of_executable('ssh')!, work, pins, target, env}
	probe.qualify(mut guest)!
	println('VINIX SSH HEALTH PASS ${host.arch} packaged OpenSSH, ordinary UID, private broker polling and boot-bound receipts')
}

fn main() {
	run() or {
		eprintln(err)
		exit(1)
	}
}
