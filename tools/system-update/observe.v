// SPDX-License-Identifier: GPL-2.0-or-later
module main

import desktop.diagnosticlog
import json2
import os
import time
import tools.development.vmtrial
import tools.fleet.fleetcore
import tools.sourcecommand
import trialboot

const health_sample_count = 3
const health_sample_spacing = 3 * time.second
const health_ssh_timeout = 10.0
const health_sample_window = (health_sample_count - 1) * health_sample_spacing

struct HealthSource {
	name    string
	address string
	port    int
	account string
	key     string
}

struct InstalledHealthSample {
	requested_ms u64
	received_ms  u64
	receipt      diagnosticlog.DesktopHealthReceipt
}

struct InstalledHealthObservation {
	format  int = 1
	review  Review
	receipt trialboot.InstalledReadyReceipt
	source  HealthSource
	samples []InstalledHealthSample
}

struct HealthEndpoint {
	host fleetcore.Host
	ssh string
	pins string
	environment map[string]string
}

fn open_health_endpoint(work string, host fleetcore.Host) !HealthEndpoint {
	mut environment := os.environ()
	environment['LC_ALL'] = 'C'
	return HealthEndpoint{host, os.find_abs_path_of_executable('ssh')!, fleetcore.ssh_pins(work, [host])!,
		environment}
}

fn (endpoint HealthEndpoint) capture(command []string, timeout f64) !sourcecommand.Output {
	argv := fleetcore.ssh_arguments(endpoint.ssh, endpoint.pins, endpoint.host, .disabled, command)
	return sourcecommand.capture(argv, endpoint.environment, timeout, boot_receipt_limit, update_stage_stopped)
}

fn read_ssh_health(output sourcecommand.Output, ready trialboot.InstalledReadyReceipt,
	challenge string) !diagnosticlog.DesktopHealthReceipt {
	if output.status !in [0, 1]! {
		return error('SSH desktop health command exited with status ${output.status}')
	}
	lines := output.stdout.split_into_lines()
	if lines.len != 1 { return error('expected one SSH desktop health receipt') }
	health := json2.decode[diagnosticlog.DesktopHealthReceipt](lines[0]) or {
		return error('invalid SSH desktop health receipt')
	}
	expected_status := if health.state == 'responsive' { 0 } else { 1 }
	if output.status != expected_status {
		return error('SSH desktop health receipt disagrees with its exit status')
	}
	verify_installed_health(health, ready, challenge)!
	return health
}

fn observe_installed_health(request Request, fingerprint string, challenge string, expected_esp string,
	previous_boot string, ready_path string, inventory string, host_name string) !InstalledHealthObservation {
	return observe_installed_health_before(request, fingerprint, challenge, expected_esp, previous_boot,
		ready_path, inventory, host_name, 0)
}

fn health_window_timeout(deadline u64, reserved time.Duration) !f64 {
	if deadline == 0 { return health_ssh_timeout }
	now := vmtrial.now()
	if now >= deadline || deadline - now <= u64(reserved) {
		return error('managed VM trial has insufficient time for desktop health observation')
	}
	available := f64(deadline - now - u64(reserved)) / f64(time.second)
	return if available < health_ssh_timeout { available } else { health_ssh_timeout }
}

fn observe_installed_health_before(request Request, fingerprint string, challenge string, expected_esp string,
	previous_boot string, ready_path string, inventory string, host_name string, deadline u64) !InstalledHealthObservation {
	health_window_timeout(deadline, health_sample_window)!
	selected := fleetcore.select_hosts(fleetcore.read_inventory(inventory)!, [host_name])!
	host := selected[0]
	checked := check_installed_ready(request, fingerprint, challenge, expected_esp,
		previous_boot, ready_path)!
	work := sourcecommand.temporary('vinix-installed-health')!
	defer { os.rmdir_all(work) or {} }
	endpoint := open_health_endpoint(work, host)!
	return observe_health_samples(checked, endpoint, deadline)
}

fn observe_health_samples(checked InstalledReadyCheck, endpoint HealthEndpoint, deadline u64) !InstalledHealthObservation {
	host := endpoint.host
	challenge := checked.receipt.installed.measurement.challenge
	mut samples := []InstalledHealthSample{cap: health_sample_count}
	start := time.sys_mono_now()
	for index in 0 .. health_sample_count {
		reserved := (health_sample_count - 1 - index) * health_sample_spacing
		if index > 0 {
			health_window_timeout(deadline, reserved + health_sample_spacing)!
			time.sleep(health_sample_spacing)
		}
		if update_stage_stopped() { return error('desktop health observation interrupted') }
		sample_challenge := new_boot_challenge()!
		if sample_challenge == challenge || samples.any(it.receipt.challenge == sample_challenge) {
			return error('could not generate a distinct desktop health challenge')
		}
		requested := time.sys_mono_now()
		timeout := health_window_timeout(deadline, reserved)!
		output := endpoint.capture(['/usr/bin/vinix-admin', 'diagnostics', 'desktop-health-receipt',
			sample_challenge], timeout) or {
			return error('${host.name} sample ${index + 1}: ${err.msg()}')
		}
		received := time.sys_mono_now()
		receipt := read_ssh_health(output, checked.receipt, sample_challenge) or {
			return error('${host.name} sample ${index + 1}: ${err.msg()}')
		}
		samples << InstalledHealthSample{(requested - start) / u64(time.millisecond),
			(received - start) / u64(time.millisecond), receipt}
	}
	return InstalledHealthObservation{
		review:  checked.review
		receipt: checked.receipt
		source:  HealthSource{host.name, host.address, host.port, host.user, host.key}
		samples: samples
	}
}
