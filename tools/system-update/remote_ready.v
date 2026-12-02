// SPDX-License-Identifier: GPL-2.0-or-later
module main

import json2
import os
import time
import tools.development.vmtrial
import tools.fleet.fleetcore
import tools.sourcecommand
import trialboot

const readiness_reserve = health_sample_window + 2 * time.second
const readiness_interval = 350 * time.millisecond
const readiness_pending_status = 75

struct ManagedSshTrialConfirmation {
	format int = 1
	ticket vmtrial.Ticket
	health InstalledHealthObservation
	readiness_attempts int
}

fn confirm_managed_trial_ssh(request Request, fingerprint string, state string,
	inventory string, host_name string) !ManagedSshTrialConfirmation {
	ticket := read_managed_trial(request.architecture, state)!
	health_window_timeout(ticket.deadline_ns, readiness_reserve)!
	media := open_installed_media(request, fingerprint)!
	defer { media.close() }
	selected := fleetcore.select_hosts(fleetcore.read_inventory(inventory)!, [host_name])!
	work := sourcecommand.temporary('vinix-trial-ready')!
	defer { os.rmdir_all(work) or {} }
	// All readiness and health requests use the same pinned endpoint and options.
	endpoint := open_health_endpoint(work, selected[0])!
	ready, attempts := collect_trial_readiness(state, ticket, endpoint)!
	checked := verify_installed_measurement(request, media, ticket.challenge, ticket.candidate_esp,
		ready.installed)!
	health := observe_health_samples(InstalledReadyCheck{review: checked.review, receipt: ready},
		endpoint, ticket.deadline_ns)!
	check_installed_media_stamp(media, request.directory)!
	commit_managed_confirmation(state, ticket, health)!
	return ManagedSshTrialConfirmation{ticket: ticket, health: health, readiness_attempts: attempts}
}

fn collect_trial_readiness(state string, ticket vmtrial.Ticket,
	endpoint HealthEndpoint) !(trialboot.InstalledReadyReceipt, int) {
	mut attempts := 0
	for {
		if update_stage_stopped() { return error('managed VM trial confirmation interrupted') }
		if vmtrial.read(state)! != ticket { return error('managed VM trial ticket changed during readiness collection') }
		timeout := health_window_timeout(ticket.deadline_ns, readiness_reserve) or {
			return error('managed VM trial has insufficient time to collect readiness and desktop health')
		}
		attempts++
		result := endpoint.capture(['/usr/bin/vinix-diagnostics', 'installed-ready', ticket.challenge], timeout) or {
			return error('${endpoint.host.name} installed readiness: ${err.msg()}')
		}
		if result.status == 0 { return decode_ssh_ready(result.stdout, ticket)!, attempts }
		if !retry_trial_readiness(result) {
			return error('${endpoint.host.name} SSH installed readiness command exited with status ${result.status}')
		}
		health_window_timeout(ticket.deadline_ns, readiness_reserve + readiness_interval) or {
			return error('managed VM trial has insufficient time to collect readiness and desktop health')
		}
		time.sleep(readiness_interval)
	}
	return error('managed VM trial readiness collection ended')
}

fn decode_ssh_ready(output string, ticket vmtrial.Ticket) !trialboot.InstalledReadyReceipt {
	lines := output.split_into_lines()
	if lines.len != 1 { return error('expected one SSH installed readiness receipt') }
	ready := json2.decode[trialboot.InstalledReadyReceipt](lines[0], strict: true) or {
		return error('invalid SSH installed readiness receipt')
	}
	verify_ready_boot(ready, ticket.previous_boot_id)!
	if ready.installed.measurement.challenge != ticket.challenge || ready.installed.slot.esp_guid != ticket.candidate_esp {
		return error('SSH installed readiness receipt differs from the trial challenge or EFI partition')
	}
	return ready
}

fn retry_trial_readiness(result sourcecommand.Output) bool {
	if result.stdout != '' { return false }
	if result.status == readiness_pending_status { return true }
	if result.status != 255 { return false }
	if result.stderr.contains('Host key verification failed') || result.stderr.contains('Permission denied')
		|| result.stderr.contains('REMOTE HOST IDENTIFICATION HAS CHANGED') {
		return false
	}
	for line in result.stderr.split_into_lines() {
		if line.starts_with('ssh: connect to host ') && (line.ends_with(': Connection refused')
			|| line.ends_with(': Connection timed out') || line.ends_with(': Operation timed out')) {
			return true
		}
		if line.starts_with('Connection reset by ') || line.starts_with('Connection closed by ')
			|| line == 'Connection timed out during banner exchange'
			|| line == 'kex_exchange_identification: Connection closed by remote host'
			|| line == 'kex_exchange_identification: read: Connection reset by peer' {
			return true
		}
	}
	return false
}
