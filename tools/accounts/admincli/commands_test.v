// SPDX-License-Identifier: GPL-2.0-or-later
module admincli

fn test_fixed_arguments_for_reviewed_changes() ! {
	path := '/home/admin/managed policy.json'
	fingerprint := '1'.repeat(64)
	policy := find(['policy', 'apply', fingerprint, path])!
	assert policy.program == packages
	assert policy.argv([fingerprint, path], false) == ['admin', 'policy-apply', fingerprint, path]
	assert policy.argv([fingerprint, path], true) == ['policy-apply', fingerprint, path]
	upgrade := find(['updates', 'apply-upgrade', fingerprint])!
	assert upgrade.argv([fingerprint], false) == ['admin', 'apply', fingerprint, 'upgrade']
	assert upgrade.argv([fingerprint], true) == ['apply', fingerprint, 'upgrade']
}

fn test_only_a_discoverable_command_with_the_right_arity_is_admitted() ! {
	for args in [['users'], ['users', 'sudo', 'id'], ['services', 'list', 'service.enable'],
		['storage', 'create', '/dev/vda'], ['network', 'hostname', 'a', 'b'],
		['diagnostics', 'watch-boot'], ['diagnostics', 'inspect'], ['diagnostics', 'inspect', '1', '2'],
		['diagnostics', 'tail'], ['diagnostics', 'tail', '1', '--system'],
		['diagnostics', 'export-last'], ['diagnostics', 'export-last', '1', '--system'],
		['diagnostics', 'boots', '--system'], ['diagnostics', 'boots', '--kind', 'boot_started'],
		['diagnostics', 'follow'], ['diagnostics', 'follow', '1', '--system'],
		['diagnostics', 'desktop-health', '1000'], ['network', 'interfaces', 'eth0'],
		['network', 'routes', 'eth0'],
		['updates', 'status-json', '--system'],
		['network', 'ipv4-profile-cancel'], ['network', 'ipv4-profile-cancel', 'one', 'two'],
		['network', 'ipv4-profile-trial-status', 'one'], ['network', 'ipv4-profile-trial-status-json', 'one'],
		['diagnostics', 'desktop-health-receipt'], ['diagnostics', 'desktop-health-receipt', 'challenge', '1000'],
		['diagnostics', 'observe', '1'], ['diagnostics', 'observe', '1', '2', '3'],
		['diagnostics', 'stack'], ['diagnostics', 'stack', '1', '--thread', '2'],
		['diagnostics', 'failures', '--system'], ['diagnostics', 'export-failures', '--system'],
		['diagnostics', 'crashes', '42'], ['diagnostics', 'export-crashes', '--system'],
		['services', 'start'], ['services', 'stop', 'owner', 'name'], ['services', 'logs', 'clock-sync'],
		['services', 'ssh-check', '/etc/ssh/custom.conf'], ['services', 'ssh-status-json', 'sshd'],
		['services', 'audit-status-json', '--directory']] {
		find(args) or { continue }
		assert false, 'accepted ${args}'
	}
	for command in commands {
		assert find([command.group, command.verb, ...command.parameters])! == command
	}
}

fn test_ssh_check_uses_the_fixed_administrator_action() ! {
	command := find(['services', 'ssh-check'])!
	assert command.program == auth
	assert command.argv([], true) == ['run', 'system-ssh-check']
	assert command.argv([], false) == ['run', 'system-ssh-check']
}

fn test_ssh_status_json_uses_the_fixed_administrator_action() ! {
	command := find(['services', 'ssh-status-json'])!
	assert command.program == auth
	assert command.argv([], true) == ['run', 'system-ssh-status-json']
	assert command.argv([], false) == ['run', 'system-ssh-status-json']
}

fn test_audit_status_json_uses_the_fixed_administrator_action() ! {
	command := find(['services', 'audit-status-json'])!
	assert command.program == auth
	assert command.argv([], true) == ['run', 'system-audit-status-json']
	assert command.argv([], false) == ['run', 'system-audit-status-json']
}

fn test_process_inspection_runs_with_the_callers_credentials() ! {
	for verb in ['inspect', 'stack'] {
		command := find(['diagnostics', verb, '42'])!
		assert command.program == '/usr/bin/vinix-diagnostics'
		assert command.argv(['42'], false) == [verb, '42']
	}
	observation := find(['diagnostics', 'observe', '42', '3'])!
	assert observation.program == '/usr/bin/vinix-diagnostics'
	assert observation.argv(['42', '3'], false) == ['observe', '42', '3']
	for verb in ['failures', 'export-failures', 'crashes', 'export-crashes'] {
		command := find(['diagnostics', verb])!
		assert command.program == '/usr/bin/vinix-diagnostics'
		assert command.argv([], false) == [verb]
	}
}

fn test_journal_readers_run_with_the_callers_credentials() ! {
	for verb in ['tail', 'follow'] {
		command := find(['diagnostics', verb, '3'])!
		assert command.program == '/usr/bin/vinix-diagnostics'
		assert command.argv(['3'], false) == [verb, '3']
		assert command.argv(['3'], true) == [verb, '3']
	}
	boots := find(['diagnostics', 'boots'])!
	assert boots.program == '/usr/bin/vinix-diagnostics'
	assert boots.argv([], false) == ['boots']
	assert boots.argv([], true) == ['boots']
	recent := find(['diagnostics', 'export-last', '3'])!
	assert recent.program == '/usr/bin/vinix-diagnostics'
	assert recent.argv(['3'], false) == ['export', '--last', '3']
	assert recent.argv(['3'], true) == ['export', '--last', '3']
}

fn test_desktop_health_runs_in_the_callers_session() ! {
	command := find(['diagnostics', 'desktop-health'])!
	assert command.program == '/usr/bin/vinix-session'
	assert command.argv([], false) == ['--desktop-health']
	challenge := 'a'.repeat(64)
	receipt := find(['diagnostics', 'desktop-health-receipt', challenge])!
	assert receipt.program == command.program
	assert receipt.argv([challenge], false) == ['--desktop-health-receipt', challenge]
}

fn test_network_inventory_runs_with_the_callers_credentials() ! {
	for verb in ['interfaces', 'routes'] {
		command := find(['network', verb])!
		assert command.program == '/usr/sbin/vinix-system'
		assert command.argv([], false) == [verb]
	}
}

fn test_network_trial_finish_uses_named_administrator_actions() ! {
	fingerprint := 'a'.repeat(64)
	for operation in ['confirm', 'cancel'] {
		verb := 'ipv4-profile-${operation}'
		command := find(['network', verb, fingerprint])!
		assert command.program == auth
		assert command.argv([fingerprint], false) == ['run', 'network-${verb}', fingerprint]
		assert command.argv([fingerprint], true) == ['run', 'network-${verb}', fingerprint]
	}
	for verb in ['ipv4-profile-trial-status', 'ipv4-profile-trial-status-json'] {
		status := find(['network', verb])!
		assert status.program == auth
		assert status.argv([], false) == ['run', 'network-' + verb]
		assert status.argv([], true) == ['run', 'network-' + verb]
	}
}

fn test_service_lifecycle_uses_named_own_account_authentication_actions() ! {
	for verb in ['start', 'stop', 'enable', 'disable'] {
		command := find(['services', verb, 'example.service'])!
		assert command.program == auth
		assert command.argv(['example.service'], false) == ['run', 'session-service-${verb}', 'example.service']
	}
}

fn test_service_logs_runs_in_the_callers_session() ! {
	command := find(['services', 'logs', 'clock-sync', '20'])!
	assert command.program == '/usr/bin/vinix-session'
	assert command.argv(['clock-sync', '20'], false) == ['--service-logs', 'clock-sync', '20']
}
