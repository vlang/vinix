// SPDX-License-Identifier: GPL-2.0-or-later
module main

import tools.development.vmtrial

struct ManagedTrialConfirmation {
	format int = 1
	ticket vmtrial.Ticket
	health InstalledHealthObservation
}

fn confirm_managed_trial(request Request, fingerprint string, state string, ready_path string,
	inventory string, host_name string) !ManagedTrialConfirmation {
	if request.architecture != 'x86_64' {
		return error('managed VM trial confirmation requires x86_64')
	}
	ticket := vmtrial.read(state)!
	health := observe_installed_health_before(request, fingerprint, ticket.challenge, ticket.candidate_esp,
		ticket.previous_boot_id, ready_path, inventory, host_name, ticket.deadline_ns)!
	if update_stage_stopped() { return error('managed VM trial confirmation interrupted') }
	vmtrial.confirm(state, ticket, health.receipt.boot_id)!
	return ManagedTrialConfirmation{ ticket: ticket, health: health }
}
