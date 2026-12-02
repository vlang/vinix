// SPDX-License-Identifier: GPL-2.0-or-later
module main

import hwhost
import json2
import os
import time
import tools.development.vmtrial
import tools.fleet.fleetcore
import tools.packages.pkgcore
import tools.qmpclient
import tools.sourcecommand

struct ManagedConfirmation {
	format int @[required]
	ticket vmtrial.Ticket @[required]
	health SSHObservation @[required]
}

fn wait_trial_ticket(vm string, previous string, mut owner hwhost.Child) !vmtrial.Ticket {
	deadline := hwhost.now_ms() + 10_000
	for hwhost.now_ms() < deadline && !owner.poll() && !hwhost.interrupted() {
		if os.exists(vm + '/slot-trial.json') {
			ticket := vmtrial.read(vm)!
			if ticket.current_esp != old_guid || ticket.candidate_esp != next_guid || ticket.previous_boot_id != previous {
				return error('managed slot trial ticket differs from the reviewed fallback and candidate')
			}
			return ticket
		}
		time.sleep(20 * time.millisecond)
	}
	return error('managed VM did not publish a trial ticket: ${owner.outcome()}')
}

fn (t BootOnceTrial) managed_trial_probe(name string, ticket vmtrial.Ticket) !HealthProbe {
	probe := t.health_probe(name, candidate_tag, original_tag, next_guid, 'boot-alternate')!
	os.write_file(os.join_path(t.state, name + '.challenge'), ticket.challenge + '\n')!
	os.write_file(os.join_path(t.state, name + '.ticket.json'), json2.encode(ticket) + '\n')!
	return HealthProbe{...probe, challenge: ticket.challenge}
}

fn (t BootOnceTrial) expire_managed_trial(vm string, manager string, previous string, review BootOnceReview) !string {
	name := 'managed-expire'
	log := os.join_path(t.state, name + '.manager.log')
	mut owner := hwhost.start_child([manager, 'trial-slot', vm, review.fingerprint, old_guid, next_guid,
		previous, '15'], {}, log)!
	defer { stop_managed_child(vm, mut owner) }
	ticket := wait_trial_ticket(vm, previous, mut owner)!
	probe := t.managed_trial_probe(name, ticket)!
	candidate := t.check_managed_boot(vm, vm + '/serial-slot-trial.log', probe, '+', previous, mut owner)!
	if pkgcore.hash_file(vm + '/vars.fd')! != review.selection.source_sha256 || owner.poll() {
		return error('a running one-shot candidate modified the normal VM firmware')
	}
	old := t.health_probe('managed-expire-original', original_tag, 'iso-preview-2026-11-28', old_guid,
		'rollback-original')!
	t.managed_wait(log, old, 'confirmation deadline expired', mut owner)!
	t.managed_wait(vm + '/serial.log', old, 'VINIX SLOT EXISTING ${old.release}', mut owner)!
	restored := t.check_managed_boot(vm, vm + '/serial.log', old, '', candidate, mut owner)!
	if restored == previous || os.exists(vm + '/slot-trial.json') {
		return error('automatic fallback reused the earlier original boot or left an active trial')
	}
	os.cp(vm + '/serial-slot-trial.log', os.join_path(t.state, name + '.qemu-serial.log'))!
	os.cp(vm + '/qemu-slot-trial.log', os.join_path(t.state, name + '.qemu.log'))!
	return restored
}

fn forward_managed_trial_ssh(vm string, port int) ! {
	mut monitor := qmpclient.connect_checked(vm + '/qmp.sock', time.sys_mono_now() + u64(5 * time.second),
		hwhost.interrupted)!
	defer { monitor.close() }
	// The fixture's packaged sshd listens on 22222; production VMs use 22.
	result := monitor.request('human-monitor-command', {'command-line': json2.Any(
		'hostfwd_add net tcp:127.0.0.1:${port}-10.0.2.15:22222')})!
	if result.str() != '' { return error('could not forward the fixture SSH listener: ${result}') }
}

fn (t BootOnceTrial) confirm_managed_slot(vm string, manager string, previous string, review BootOnceReview) !string {
	name := 'managed-confirm'
	log := os.join_path(t.state, name + '.manager.log')
	work := sourcecommand.temporary('vslot-manage')!
	defer { os.rmdir_all(work) or {} }
	mut identity := setup_ssh_identity(work, t.state)!
	defer { identity.agent.stop() }
	port := ssh_trial_port()!
	mut owner := hwhost.start_child([manager, 'trial-slot', vm, review.fingerprint, old_guid, next_guid,
		previous, '42'], {}, log)!
	defer { stop_managed_child(vm, mut owner) }
	ticket := wait_trial_ticket(vm, previous, mut owner)!
	probe := t.managed_trial_probe(name, ticket)!
	mut serial := health_serial(vm + '/serial.sock', mut owner)!
	defer { serial.close() or {} }
	forward_managed_trial_ssh(vm, port)!
	t.wait_health_receipt(probe, mut serial, mut owner, hwhost.now_ms() + 24_000,
		HealthControl{previous_boot: previous, ssh_client_key: identity.public})!
	key := os.read_file(os.join_path(t.state, name + '.ssh-host-key'))!.trim_space()
	host := fleetcore.parse_host(['desktop', '127.0.0.1', port.str(), ssh_owner, key,
		'/home/${ssh_owner}/approved.json'])!
	inventory := os.join_path(t.state, 'inventory.tsv')
	os.write_file(inventory, host.row() + '\n')!
	pins := fleetcore.ssh_pins(t.state, [host])!
	ready := ready_receipt(t.state, name)!
	check_ssh_guest(os.find_abs_path_of_executable('ssh')!, pins, host, identity.environment, t.state,
		ready.boot_id)!
	result := sourcecommand.capture([t.signing.update, 'confirm-managed-trial', ...probe.approval, vm,
		os.join_path(t.state, name + '.ready.json'), inventory, host.name], identity.environment, 45,
		pkgcore.max_metadata, hwhost.interrupted)!
	os.write_file(os.join_path(t.state, 'confirmed.json'), result.stdout)!
	os.write_file(os.join_path(t.state, 'confirmed.stderr'), result.stderr)!
	if result.status != 0 { return error('managed SSH confirmation failed: ${result.stderr}') }
	proof := json2.decode[ManagedConfirmation](result.stdout)!
	if proof.format != 1 || proof.ticket.challenge != ticket.challenge || proof.ticket.candidate_esp != next_guid
		|| proof.ticket.previous_boot_id != previous {
		return error('confirmation does not name the active managed ticket')
	}
	verify_ssh_observation(proof.health, ready, host)!
	t.managed_wait(log, probe, 'confirmed for this boot', mut owner)!
	for vmtrial.now() < ticket.deadline_ns + u64(500 * time.millisecond) {
		if owner.poll() || hwhost.interrupted() { return error('confirmed guest stopped before the original trial deadline') }
		time.sleep(50 * time.millisecond)
	}
	if pkgcore.hash_file(vm + '/vars.fd')! != review.selection.source_sha256 || os.exists(vm + '/slot-trial.json') {
		return error('confirmation changed normal firmware or left an active trial')
	}
	if serial.write_string('P\n')! != 2 { return error('partial test pause request') }
	await_ssh_pause(mut serial, mut owner)!
	if serial.write_string('Q\n')! != 2 { return error('partial fixture shutdown request') }
	wait_managed_exit(name, mut owner)!
	return ready.boot_id
}

fn boot_managed_slot_trial(args []string) ! {
	if args.len != 6 {
		return error('usage: --managed-slot-trial SYSTEM_UPDATE OVMF_TOOL VM_TOOL SIGNED_STATE SSH_TRIAL_STATE NEW_STATE_DIR')
	}
	update, tool, manager, reference, trial, state := os.abs_path(args[0]), os.abs_path(args[1]), os.abs_path(args[2]), os.abs_path(args[3]), os.abs_path(args[4]), os.abs_path(args[5])
	hwhost.watch_interrupts()
	host := hwhost.find_host(hwhost.find_root(@FILE)!, 'x86_64', '')!
	disk := managed_pin(os.join_path(reference, 'target.raw'))!
	variables := managed_pin(os.join_path(trial, 'original-vars.fd'))!
	pins := os.read_lines(os.join_path(trial, 'input-sha256.txt'))!
	if pins.len != 2 || pins[0].fields() != [disk.sha256, 'target.raw']
		|| pins[1].fields() != [variables.sha256, 'original-vars.fd'] {
		return error('managed slot trial input differs from the signed SSH fixture')
	}
	os.mkdir(state, mode: 0o700)!
	initialise_managed_vm(manager, state, host, disk, variables.path, true)!
	vm := os.join_path(state, 'vm')
	first_review := review_once(tool, state, 'review-expiring-slot-trial', vm + '/vars.fd')!
	t := BootOnceTrial{host: host, signing: Signing{update: update}, reference: reference, state: state,
		reviewed: first_review}
	prior := ready_receipt(reference, 'rollback-original')!.boot_id
	restored := t.expire_managed_trial(vm, manager, prior, first_review)!
	review := review_once(tool, state, 'review-confirmed-slot-trial', vm + '/vars.fd')!
	confirmed := t.confirm_managed_slot(vm, manager, restored, review)!
	if pkgcore.hash_file(disk.path)! != disk.sha256 || pkgcore.hash_file(variables.path)! != variables.sha256 {
		return error('managed trials modified a retained signed disk or original firmware')
	}
	println('MANAGED SLOT TRIAL PASS original-restored=${restored} candidate-confirmed=${confirmed}')
}
