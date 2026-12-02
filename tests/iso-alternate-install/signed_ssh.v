// SPDX-License-Identifier: GPL-2.0-or-later
module main

import desktop.diagnosticlog
import hwhost
import json2
import net
import net.unix
import os
import time
import tools.accounts.trialboot
import tools.fleet.fleetcore
import tools.packages.pkgcore
import tools.sourcecommand

const ssh_ready_prefix = 'INSTALLED SSH READY '
const ssh_owner = 'desktop-owner'

fn ssh_trial_devices(forward string) []string {
	return ['-smp', '2', '-object', 'rng-random,filename=/dev/urandom,id=fixture-rng', '-device',
		'virtio-rng-pci,rng=fixture-rng', '-device', 'e1000,netdev=ssh',
		'-netdev', 'user,id=ssh,restrict=on' + forward]
}

fn stage_signed_ssh(host hwhost.Host, state string, input string) !string {
	stage := os.join_path(state, 'signed-ssh-payload')
	for directory in ['bin', 'etc/pam.d', 'etc/ssh', 'etc/vinix', 'lib', 'usr/bin', 'usr/sbin',
		'usr/lib/security', 'usr/lib/ssh', 'var/empty'] {
		os.mkdir_all(os.join_path(stage, directory))!
	}
	for name in ['bin/busybox', 'etc/passwd', 'etc/group', 'etc/shadow', 'usr/bin/ssh-keygen',
		'usr/sbin/sshd.pam', 'usr/lib/ssh/sshd-session.pam', 'usr/lib/libcrypto.so.3',
		'usr/lib/libpam.so.0', 'usr/lib/libz.so.1', 'usr/lib/security/pam_exec.so',
		'usr/lib/security/pam_nologin.so', 'usr/lib/security/pam_permit.so',
		'lib/ld-musl-x86_64.so.1', 'etc/pam.d/vinix-sshd'] {
		path := os.real_path(os.join_path(input, name))
		checked(['cp', '-p', path, os.join_path(stage, name)])!
	}
	os.symlink('/bin/busybox', stage + '/bin/sh')!
	os.symlink('sshd.pam', stage + '/usr/sbin/sshd')!
	os.symlink('ld-musl-x86_64.so.1', stage + '/lib/libc.musl-x86_64.so.1')!
	os.chmod(stage + '/etc/shadow', 0o600)!
	os.write_file(stage + '/etc/vinix/auth.conf', 'scrypt_ln = 10\n')!
	os.write_file(stage + '/etc/ssh/sshd_config', 'UsePAM yes\nPAMServiceName vinix-sshd\n'
		+ 'PasswordAuthentication no\nKbdInteractiveAuthentication no\nPermitRootLogin no\n'
		+ 'AllowUsers ${ssh_owner}\nAllowTcpForwarding no\nAllowStreamLocalForwarding no\n'
		+ 'AllowAgentForwarding no\nX11Forwarding no\n')!
	for name, destination in {'account': 'usr/sbin/vinix-account', 'auth': 'usr/bin/vinix-auth'} {
		binary := hwhost.build_program_with_flags(host, host.root + '/tools/accounts/${name}.v',
			os.join_path(state, 'guest', name), os.base(destination), ['.', 'tools/accounts'],
			['-manualfree', '-enable-globals'])!
		os.cp(binary, os.join_path(stage, destination))!
	}
	return stage
}

struct SSHObservation {
	format  int @[required]
	receipt trialboot.InstalledReadyReceipt @[required]
	source  SSHObservationSource @[required]
	samples []SSHObservationSample @[required]
}

struct SSHObservationSource {
	name    string @[required]
	address string @[required]
	port    int @[required]
	account string @[required]
	key     string @[required]
}

struct SSHObservationSample {
	requested_ms u64 @[required]
	received_ms  u64 @[required]
	receipt      diagnosticlog.DesktopHealthReceipt @[required]
}

struct SSHPromotionSelection {
	format   int @[required]
	health   SSHObservation @[required]
	firmware HealthPromotionImage @[required]
	template TemplateChangeProof @[required]
}

fn verify_ssh_observation(record SSHObservation, ready trialboot.InstalledReadyReceipt, host fleetcore.Host) ! {
	if record.format != 1 || record.receipt != ready || record.samples.len != live_samples
		|| record.source != SSHObservationSource{host.name, host.address, host.port, host.user, host.key} {
		return error('SSH observation does not identify the verified installed boot and pinned endpoint')
	}
	mut challenges := map[string]bool{}
	for index, sample in record.samples {
		receipt := sample.receipt
		if receipt.format != 1 || receipt.boot_id != ready.boot_id || receipt.state != 'responsive'
			|| !pkgcore.digest_valid(receipt.challenge) || receipt.challenge in challenges
			|| receipt.challenge == ready.installed.measurement.challenge
			|| sample.received_ms < sample.requested_ms
			|| (index > 0 && sample.requested_ms < record.samples[index - 1].received_ms + 3000) {
			return error('SSH sample does not bind three spaced challenges to the verified boot')
		}
		challenges[receipt.challenge] = true
	}
}

fn (t BootOnceTrial) select_over_ssh(observe []string, env map[string]string,
	ready trialboot.InstalledReadyReceipt, host fleetcore.Host) ! {
	bank := os.join_path(t.state, 'template-bank')
	os.mkdir(bank, mode: 0o700)!
	source_sha := t.reviewed.selection.source_sha256
	select_test_template(t.tool, bank, 'none', t.source, source_sha, old_guid,
		os.join_path(t.state, 'select-original.json'))!
	review := checked_output([t.tool, 'review-promote', t.source, old_guid, next_guid])!
	os.write_file(os.join_path(t.state, 'review-ssh-promotion.json'), review)!
	plan := json2.decode[PromotionReview](review)!
	reference := os.join_path(t.state, 'offline-promoted-vars.fd')
	checked_output([t.tool, 'stage-promote', plan.fingerprint, t.source, old_guid, next_guid,
		reference])!
	digest := pkgcore.hash_file(reference)!
	command := [t.signing.update, 'select-healthy-promotion', ...observe[2..], plan.fingerprint,
		bank, source_sha, old_guid]
	result := sourcecommand.capture(command, env, 60, pkgcore.max_metadata, hwhost.interrupted)!
	os.write_file(os.join_path(t.state, 'ssh-selected.json'), result.stdout)!
	os.write_file(os.join_path(t.state, 'ssh-selected.stderr'), result.stderr)!
	if result.status != 0 { return error('signed SSH template selection failed: ${result.stderr}') }
	receipt := json2.decode[SSHPromotionSelection](result.stdout)!
	verify_ssh_observation(receipt.health, ready, host)!
	selected := checked_output([t.tool, 'selected-template', bank])!
	os.write_file(os.join_path(t.state, 'selected-after-ssh.json'), selected)!
	if receipt.format != 1 || receipt.firmware.sha256 != digest
		|| receipt.template.previous_sha256 != source_sha || receipt.template.selected.sha256 != digest
		|| receipt.template.selected.default_esp != next_guid
		|| json2.decode[SelectedTemplateProof](selected)! != receipt.template.selected {
		return error('SSH promotion did not select the reviewed candidate bytes and ESP')
	}
	working := os.join_path(t.state, 'selected-working-vars.fd')
	checked_output([t.tool, 'prepare-template', bank, digest, working])!
	if pkgcore.hash_file(working)! != digest {
		return error('prepared template differs from the approved offline promotion')
	}
}

fn ssh_trial_port() !int {
	mut listener := net.listen_tcp(.ip, '127.0.0.1:0')!
	defer { listener.close() or {} }
	return int(listener.addr()!.port()!)
}

fn await_ssh_pause(mut serial unix.StreamConn, mut child hwhost.Child) ! {
	deadline := hwhost.now_ms() + 10_000
	mut lines := hwhost.LineSplitter{}
	mut buffer := []u8{len: 1024}
	mut received := 0
	for hwhost.now_ms() < deadline && !child.poll() && !hwhost.interrupted() {
		serial.wait_for_read() or { continue }
		count := serial.read(mut buffer)!
		received += count
		if received > serial_health_limit { return error('SSH pause output exceeded its byte limit') }
		for raw in lines.feed(buffer[..count]) {
			line := hwhost.clean_line(raw).trim_space()
			if line.starts_with('VINIX SLOT FAIL ') { return error(line) }
			if line == 'INSTALLED SSH POLLING PAUSED' { return }
		}
	}
	return error('installed guest did not confirm that desktop polling stopped')
}

fn check_ssh_guest(ssh string, pins string, host fleetcore.Host, env map[string]string,
	state string, boot_id string) ! {
	for command, expected in {
		'/bin/busybox id -u': '1000'
		'/bin/busybox cat /proc/sys/kernel/random/boot_id': boot_id
	} {
		result := wait_ssh_fixture(ssh, pins, host, env, command.split(' '),
			os.join_path(state, 'ssh-' + command.fields()[1] + '.log'))!
		if result.status != 0 || result.stdout.trim_space() != expected {
			return error('pinned SSH ${command} did not report ${expected}: ${result.stdout}${result.stderr}')
		}
	}
}

fn wait_ssh_fixture(ssh string, pins string, host fleetcore.Host, env map[string]string,
	command []string, log_path string) !sourcecommand.Output {
	mut log := os.create(log_path)!
	defer { log.close() }
	deadline := hwhost.now_ms() + 35_000
	for {
		result := sourcecommand.capture(fleetcore.ssh_arguments(ssh, pins, host, .disabled, command),
			env, 15, 4096, hwhost.interrupted)!
		log.writeln('exit ${result.status}\n${result.stdout}${result.stderr}')!
		if hwhost.now_ms() >= deadline || result.status != 255
			|| !['Connection refused', 'Connection reset', 'Connection closed', 'timed out'].any(result.stderr.contains(it)) {
			return result
		}
		time.sleep(100 * time.millisecond)
	}
	return error('fixture SSH startup wait ended')
}

fn (t BootOnceTrial) observe_signed_ssh(probe HealthProbe, previous string, client_public string,
	env map[string]string, work string) ! {
	port := ssh_trial_port()!
	serial_path := work + '/serial.sock'
	log := os.join_path(t.state, 'trial-serial.log')
	serial_cfg := 'socket,id=slot,path=${serial_path.replace(',', ',,')},server=on,wait=on,logfile=${log.replace(',', ',,')}'
	devices := ssh_trial_devices(',hostfwd=tcp:127.0.0.1:${port}-10.0.2.15:22222')
	argv := [t.host.qemu, ...retained_argv(t.host, t.disk, t.staged), ...devices, '-no-reboot',
		'-object', 'filter-dump,id=sshtrace,netdev=ssh,file=${t.state.replace(',', ',,')}/ssh-network.pcap',
		'-chardev', serial_cfg, '-serial', 'chardev:slot']
	os.write_file(os.join_path(t.state, 'trial.argv.json'), json2.encode(argv) + '\n')!
	mut child := hwhost.start_child(argv, {}, os.join_path(t.state, 'trial-qemu.log'))!
	defer { child.stop() }
	mut serial := health_serial(serial_path, mut child)!
	defer { serial.close() or {} }
	t.wait_health_receipt(probe, mut serial, mut child, hwhost.now_ms() + 120_000,
		HealthControl{previous_boot: previous, ssh_client_key: client_public})!
	key := os.read_file(os.join_path(t.state, probe.name + '.ssh-host-key'))!.trim_space()
	host := fleetcore.parse_host(['desktop', '127.0.0.1', port.str(), ssh_owner, key,
		'/home/${ssh_owner}/approved.json'])!
	inventory := os.join_path(t.state, 'inventory.tsv')
	os.write_file(inventory, host.row() + '\n')!
	pins := fleetcore.ssh_pins(t.state, [host])!
	ssh := os.find_abs_path_of_executable('ssh')!
	ready := ready_receipt(t.state, probe.name)!
	check_ssh_guest(ssh, pins, host, env, t.state, ready.boot_id)!
	path := os.join_path(t.state, probe.name + '.ready.json')
	observe := [t.signing.update, 'observe-installed-health', ...probe.approval, probe.challenge,
		probe.esp, previous, path, inventory, host.name]
	healthy := sourcecommand.capture(observe, env, 60, pkgcore.max_metadata, hwhost.interrupted)!
	observation := os.join_path(t.state, 'ssh-healthy.json')
	os.write_file(observation, healthy.stdout)!
	os.write_file(os.join_path(t.state, 'ssh-healthy.stderr'), healthy.stderr)!
	if healthy.status != 0 { return error('signed desktop SSH observation failed: ${healthy.stderr}') }
	verify_ssh_observation(json2.decode[SSHObservation](healthy.stdout)!, ready, host)!
	t.select_over_ssh(observe, env, ready, host)!
	if serial.write_string('P\n')! != 2 { return error('partial desktop pause request') }
	await_ssh_pause(mut serial, mut child)!
	time.sleep(5500 * time.millisecond)
	stalled := sourcecommand.capture(observe, env, 30, pkgcore.max_metadata, hwhost.interrupted)!
	os.write_file(os.join_path(t.state, 'ssh-stalled.stderr'), stalled.stderr)!
	if stalled.status == 0 || stalled.stdout != '' || !stalled.stderr.contains('sample 1: desktop health reported stalled') {
		return error('signed SSH observer did not refuse a real broker stall: ${stalled.stderr}${stalled.stdout}')
	}
	if serial.write_string('Q\n')! != 2 { return error('partial desktop shutdown request') }
	for _ in 0 .. 100 {
		if child.poll() {
			if child.exit_code() == 0 { return }
			return error('installed SSH guest exited with ${child.exit_code()}')
		}
		time.sleep(100 * time.millisecond)
	}
	return error('installed SSH guest did not power off')
}

fn boot_ssh_health(args []string) ! {
	if args.len != 5 {
		return error('usage: run --boot-health-ssh BOOT_ONCE SYSTEM_UPDATE SIGNED_SSH_EVIDENCE_DIR OVMF_VARS NEW_STATE_DIR')
	}
	hwhost.watch_interrupts()
	// Discover the Ethernet firmware entries on the baseline boot so the
	// candidate sees the same emulated hardware with BootNext pending.
	t := prepare_boot_once_with_devices(args, true, ssh_trial_devices(''))!
	candidate := t.health_probe('health-ssh-candidate', candidate_tag, original_tag, next_guid, 'boot-alternate')!
	original := t.health_probe('health-ssh-original', original_tag, 'iso-preview-2026-11-28',
		old_guid, 'rollback-original')!
	t.preflight_health_receipt(candidate)!
	previous := t.verify_ready_baseline(original)!
	work := sourcecommand.temporary('slot-ssh')!
	defer { os.rmdir_all(work) or {} }
	mut identity := setup_ssh_identity(work, t.state)!
	defer { identity.agent.stop() }
	t.observe_signed_ssh(candidate, previous, identity.public, identity.environment, work)!
	t.check_firmware()!
	println('SIGNED EXT2 SSH PASS verified candidate, ordinary UID, live observation, template selection and real stall refusal')
}

struct TrialSshIdentity {
	public string
	environment map[string]string
mut:
	agent hwhost.Child
}

fn setup_ssh_identity(work string, state string) !TrialSshIdentity {
	client := work + '/client'
	checked_output(['ssh-keygen', '-q', '-N', '', '-t', 'ed25519', '-f', client])!
	public := os.read_file(client + '.pub')!.fields()
	if public.len < 2 || public[0] != 'ssh-ed25519' { return error('invalid trial client key') }
	socket := work + '/agent.sock'
	mut agent := hwhost.start_child(['ssh-agent', '-D', '-a', socket], {}, os.join_path(state,
		'ssh-agent.log'))!
	mut ready := false
	defer { if !ready { agent.stop() } }
	for _ in 0 .. 50 {
		if os.exists(socket) || agent.poll() { break }
		time.sleep(50 * time.millisecond)
	}
	mut env := os.environ()
	env['SSH_AUTH_SOCK'] = socket
	add := sourcecommand.capture(['ssh-add', client], env, 10, 4096, hwhost.interrupted)!
	if add.status != 0 { return error('cannot add the disposable trial client key: ${add.stderr}') }
	os.rm(client)!
	ready = true
	return TrialSshIdentity{public[1], env, agent}
}
