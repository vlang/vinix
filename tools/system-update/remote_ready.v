// SPDX-License-Identifier: GPL-2.0-or-later
module main

import desktop.diagnosticlog
import json2
import os
import strconv
import time
import tools.development.vmtrial
import tools.fleet.fleetcore
import tools.packages.pkgcore
import tools.sourcecommand
import trialboot

const readiness_reserve = health_sample_window + 2 * time.second
const readiness_interval = 350 * time.millisecond
const readiness_pending_status = 75
const max_readiness_seconds = 120

struct ReadinessTarget {
	challenge string
	esp string
	previous_boot string
}

struct ReadinessWindow {
	budget time.Duration
	trial_deadline u64
	before_attempt fn () !
}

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
	target := ReadinessTarget{ticket.challenge, ticket.candidate_esp, ticket.previous_boot_id}
	window := ReadinessWindow{
		trial_deadline: ticket.deadline_ns
		before_attempt: fn [state, ticket] () ! {
			if vmtrial.read(state)! != ticket {
				return error('managed VM trial ticket changed during readiness collection')
			}
		}
	}
	health, attempts := observe_pinned_boot(request, media, target, inventory, host_name, window)!
	commit_managed_confirmation(state, ticket, health)!
	return ManagedSshTrialConfirmation{ticket: ticket, health: health, readiness_attempts: attempts}
}

fn parse_readiness_budget(value string) !time.Duration {
	message := 'expected a readiness wait from 1 to ${max_readiness_seconds} seconds'
	if value.len == 0 || value.len > 3 { return error(message) }
	for byte in value {
		if byte < `0` || byte > `9` { return error(message) }
	}
	seconds := strconv.atoi(value) or { return error(message) }
	if seconds < 1 || seconds > max_readiness_seconds { return error(message) }
	return time.Duration(seconds) * time.second
}

fn observe_installed_health_ssh(request Request, fingerprint string, challenge string, expected_esp string,
	previous_boot string, inventory string, host_name string, seconds string) !InstalledHealthObservation {
	if !pkgcore.digest_valid(challenge) { return error('invalid expected installed boot challenge') }
	esp := expected_esp.to_lower()
	if !trialboot.valid_guid(esp) { return error('expected the EFI partition GPT UUID') }
	if !diagnosticlog.valid_boot_id(previous_boot) { return error('expected the previous kernel boot UUID') }
	window := ReadinessWindow{budget: parse_readiness_budget(seconds)!, before_attempt: fn () ! {}}
	media := open_installed_media(request, fingerprint)!
	defer { media.close() }
	health, _ := observe_pinned_boot(request, media, ReadinessTarget{challenge, esp, previous_boot},
		inventory, host_name, window)!
	return health
}

fn observe_pinned_boot(request Request, media ReviewedMedia, target ReadinessTarget, inventory string,
	host_name string, window ReadinessWindow) !(InstalledHealthObservation, int) {
	selected := fleetcore.select_hosts(fleetcore.read_inventory(inventory)!, [host_name])!
	work := sourcecommand.temporary('vinix-ssh-ready')!
	defer { os.rmdir_all(work) or {} }
	// All readiness and health requests use the same pinned endpoint and options.
	endpoint := open_health_endpoint(work, selected[0])!
	deadline := if window.trial_deadline != 0 { window.trial_deadline } else { vmtrial.now() + u64(window.budget) }
	reserve := if window.trial_deadline != 0 { readiness_reserve } else { time.Duration(0) }
	ready, attempts := collect_ssh_readiness(target, endpoint, deadline, reserve, window.before_attempt)!
	checked := verify_installed_measurement(request, media, target.challenge, target.esp,
		ready.installed)!
	health := observe_health_samples(InstalledReadyCheck{review: checked.review, receipt: ready},
		endpoint, window.trial_deadline)!
	check_installed_media_stamp(media, request.directory)!
	return health, attempts
}

fn ssh_readiness_timeout(deadline u64, reserve time.Duration) !f64 {
	return health_window_timeout(deadline, reserve) or { error('SSH installed readiness window elapsed') }
}

fn collect_ssh_readiness(target ReadinessTarget, endpoint HealthEndpoint, deadline u64, reserve time.Duration,
	before_attempt fn () !) !(trialboot.InstalledReadyReceipt, int) {
	mut attempts := 0
	for {
		if update_stage_stopped() { return error('SSH installed readiness collection interrupted') }
		before_attempt()!
		timeout := ssh_readiness_timeout(deadline, reserve)!
		attempts++
		result := endpoint.capture(['/usr/bin/vinix-diagnostics', 'installed-ready', target.challenge], timeout) or {
			return error('${endpoint.host.name} installed readiness: ${err.msg()}')
		}
		if result.status == 0 {
			ssh_readiness_timeout(deadline, reserve)!
			return decode_ssh_ready(result.stdout, target)!, attempts
		}
		if !retry_ssh_readiness(result) {
			return error('${endpoint.host.name} SSH installed readiness command exited with status ${result.status}')
		}
		ssh_readiness_timeout(deadline, reserve + readiness_interval)!
		time.sleep(readiness_interval)
	}
	return error('SSH installed readiness collection ended')
}

fn decode_ssh_ready(output string, target ReadinessTarget) !trialboot.InstalledReadyReceipt {
	lines := output.split_into_lines()
	if lines.len != 1 { return error('expected one SSH installed readiness receipt') }
	ready := json2.decode[trialboot.InstalledReadyReceipt](lines[0], strict: true) or {
		return error('invalid SSH installed readiness receipt')
	}
	verify_ready_boot(ready, target.previous_boot)!
	if ready.installed.measurement.challenge != target.challenge || ready.installed.slot.esp_guid != target.esp {
		return error('SSH installed readiness receipt differs from the expected challenge or EFI partition')
	}
	return ready
}

fn retry_ssh_readiness(result sourcecommand.Output) bool {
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
