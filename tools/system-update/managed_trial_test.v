// SPDX-License-Identifier: GPL-2.0-or-later
module main

import crypto.rand
import json2
import os
import time
import tools.development.vmtrial
import tools.sourcecommand
import trialboot

fn test_managed_trial_confirmation_checks_remaining_spacing_before_inputs() {
	state := os.join_path(os.temp_dir(), 'vinix-trial-update-' + rand.bytes(8)!.hex())
	os.mkdir(state, mode: 0o700)!
	defer { os.rmdir_all(state) or {} }
	ticket := vmtrial.Ticket{
		format:           1
		challenge:        rand.bytes(32)!.hex()
		current_esp:      '20000000-0000-4000-8000-000000000001'
		candidate_esp:    '20000000-0000-4000-8000-000000000002'
		previous_boot_id: '11111111-2222-4333-8444-555555555555'
		deadline_ns:      vmtrial.now() + u64(5 * time.second)
	}
	vmtrial.publish(state, ticket)!
	request := Request{architecture: 'x86_64'}
	if _ := confirm_managed_trial(request, '0'.repeat(64), state, 'missing-ready',
		'missing-inventory', 'desktop') {
		assert false, 'confirmation accepted without time for health samples'
	} else {
		assert err.msg().contains('insufficient time for desktop health observation')
	}
	assert !vmtrial.accepted(state, ticket)!
	if _ := confirm_managed_trial_ssh(request, '0'.repeat(64), state, 'missing-inventory', 'desktop') {
		assert false, 'SSH confirmation accepted without time for readiness and health samples'
	} else {
		assert err.msg().contains('insufficient time for desktop health observation')
	}
	vmtrial.close(state, ticket)!
}

fn test_ssh_trial_retries_only_startup_responses_without_receipts() {
	for result in [sourcecommand.Output{status: 75},
		sourcecommand.Output{status: 255, stderr: 'ssh: connect to host 127.0.0.1 port 2222: Connection refused\n'},
		sourcecommand.Output{status: 255, stderr: 'Connection timed out during banner exchange\n'},
		sourcecommand.Output{status: 255, stderr: 'kex_exchange_identification: Connection closed by remote host\n'}] {
		assert retry_ssh_readiness(result)
	}
	for result in [sourcecommand.Output{status: 75, stdout: '{}\n'},
		sourcecommand.Output{status: 1, stderr: 'invalid or stale readiness stamp'},
		sourcecommand.Output{status: 255, stderr: 'Host key verification failed.'},
		sourcecommand.Output{status: 255, stderr: 'desktop@127.0.0.1: Permission denied (publickey).'},
		sourcecommand.Output{status: 255, stderr: 'ssh: Could not resolve hostname desktop: Name or service not known'}] {
		assert !retry_ssh_readiness(result)
	}
}

fn test_ssh_readiness_is_bound_to_exact_trial() ! {
	ticket := vmtrial.Ticket{
		format: 1
		challenge: 'b'.repeat(64)
		current_esp: '20000000-0000-4000-8000-000000000001'
		candidate_esp: '20000000-0000-4000-8000-000000000002'
		previous_boot_id: '11111111-2222-4333-8444-555555555555'
		deadline_ns: 1
	}
	installed := trialboot.InstalledReceipt{
		measurement: trialboot.Receipt{format: 1, challenge: ticket.challenge, architecture: 'x86_64',
			release: 'iso-preview-2026-12-02', root: 'ext2', release_sha256: 'a'.repeat(64),
			image_id_sha256: 'a'.repeat(64), init_sha256: 'a'.repeat(64)}
		slot: trialboot.InstalledSlot{disk_guid: '30000000-0000-4000-8000-000000000001',
			esp_guid: ticket.candidate_esp, root_guid: '40000000-0000-4000-8000-000000000001'}
	}
	ready := trialboot.InstalledReadyReceipt{format: 1, installed: installed,
		boot_id: '66666666-7777-4888-9999-aaaaaaaaaaaa', condition: trialboot.desktop_ready_condition}
	text := json2.encode(ready)
	target := ReadinessTarget{ticket.challenge, ticket.candidate_esp, ticket.previous_boot_id}
	assert decode_ssh_ready(text + '\n', target)! == ready
	for invalid in [text + '\n' + text,
		text.replace(ticket.challenge, 'c'.repeat(64)), text.replace(ticket.candidate_esp, ticket.current_esp),
		text.replace(ready.boot_id, ticket.previous_boot_id), text.replace(ready.condition, 'boot-started')] {
		decode_ssh_ready(invalid, target) or { continue }
		return error('accepted an invalid SSH first-frame receipt')
	}
}

fn test_ssh_readiness_budget_has_explicit_decimal_limits() ! {
	assert parse_readiness_budget('1')! == time.second
	assert parse_readiness_budget('120')! == 120 * time.second
	for invalid in ['', '0', '121', '+1', '1.0', '1 ', '2000'] {
		parse_readiness_budget(invalid) or { continue }
		return error('accepted an invalid SSH readiness budget ${invalid}')
	}
}
