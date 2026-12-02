// SPDX-License-Identifier: GPL-2.0-or-later
// Copyright (c) 2026 Alexander Medvednikov
module authcore

import os

// Every action file that ships must be one the service accepts, and must
// run a program this repository builds.
fn test_shipped_actions_parse() ! {
	directory := os.join_path(os.dir(@FILE), '..', 'actions')
	names := os.ls(directory)!
	assert names.len >= 10
	for name in names {
		action := parse_action(name, os.read_file(os.join_path(directory, name))!) or {
			assert false, '${name}: ${err.msg()}'
			continue
		}
		assert action.exec in ['/usr/sbin/vinix-system', '/usr/sbin/vinix-account', '/usr/bin/vinix-package', '/usr/sbin/vinix-session', '/usr/bin/vinix-session', '/usr/sbin/vinix-volume', '/usr/sbin/vinix-security-events'], name
		if action.exec == '/usr/sbin/vinix-volume' || name == 'storage-map-apply' {
			assert action.exec == '/usr/sbin/vinix-volume' && action.auth == .admin && !action.input
			match name {
				'storage-map-apply' {
					assert action.args == ['apply-map']
					assert action.params.map(it.kind) == [ParamKind.text, .number, .text, .text, .choice, .text]
					assert action.params[4].choices == ['ro', 'rw']
				}
				'storage-grow-apply' {
					assert action.args == ['apply-grow']
					assert action.params.map(it.kind) == [ParamKind.text, .text, .text]
				}
				'storage-remove-apply' {
					assert action.args == ['apply-remove']
					assert action.params.map(it.kind) == [ParamKind.text, .text]
				}
				else { assert false, name }
			}
		}
		if action.exec == '/usr/sbin/vinix-session' || action.auth == .account {
			assert name == 'packages-launch' && action.exec == '/usr/sbin/vinix-session' && action.auth == .account && action.args == ['package-launch'] && action.input && action.params.len == 0
		}
		if action.exec == '/usr/bin/vinix-package' {
			assert name == 'packages-change' && action.auth == .admin && action.args == ['admin-authorize'] && action.input && action.params.len == 0
		}
		if action.exec == '/usr/bin/vinix-session' || name.starts_with('session-service-') {
			verb := name.all_after('session-service-')
			assert name.starts_with('session-service-') && verb in ['start', 'stop', 'enable', 'disable']
			assert action.exec == '/usr/bin/vinix-session' && action.auth == .self
			assert action.args == ['--authorized-service-control', verb] && !action.input
			assert action.params.len == 1 && action.params[0].kind == .service_name
			assert action.params[0].accepts('-fixture.Service')
			assert !action.params[0].accepts('/bin/sh') && !action.params[0].accepts('line\nbreak')
		}
		// Account and network configuration actions require an administrator.
		if action.exec == '/usr/sbin/vinix-account' || name == 'hostname-set' || name.starts_with('network-hosts-') {
			assert action.auth == .admin, name
		}
		if name == 'account-ssh-inventory' {
			assert action.exec == '/usr/sbin/vinix-account' && action.args == ['ssh-snapshot-inventory']
			assert !action.input && action.params.map(it.kind) == [ParamKind.text]
		}
		if name in ['network-hosts-set', 'network-hosts-remove'] {
			assert action.exec == '/usr/sbin/vinix-system', name
			assert action.args == ['hosts', 'apply-' + name.all_after('network-hosts-')], name
			assert !action.input, name
			assert action.params.len == if name == 'network-hosts-set' { 3 } else { 2 }, name
		}
		if name.starts_with('network-dns-') {
			mode := name.all_after('network-dns-')
			assert mode in ['static', 'dhcp']
			assert action.exec == '/usr/sbin/vinix-system' && action.auth == .admin
			assert action.args == ['dns', 'apply-' + mode] && !action.input
			assert action.params.map(it.kind) == if mode == 'static' { [ParamKind.text, .text] } else { [ParamKind.text] }
		}
		if name in ['network-ipv4-gateway', 'network-ipv4-profile'] {
			assert action.exec == '/usr/sbin/vinix-system' && action.auth == .admin
			assert action.args == ['ipv4', name.all_after('network-ipv4-') + '-apply'] && !action.input
			assert action.params.map(it.kind) == [ParamKind.text, .text]
		}
		if name in ['network-ipv4-profile-trial', 'network-ipv4-profile-confirm', 'network-ipv4-profile-cancel'] {
			assert action.exec == '/usr/sbin/vinix-system' && action.auth == .admin && !action.input
			assert action.args == ['ipv4', name.all_after('network-ipv4-')]
			assert action.params.map(it.kind) == if name.ends_with('-trial') {
				[ParamKind.text, .text, .number]
			} else {
				[ParamKind.text]
			}
		}
		if name in ['network-ipv4-profile-trial-status', 'network-ipv4-profile-trial-status-json'] {
			assert action.exec == '/usr/sbin/vinix-system' && action.auth == .admin && !action.input
			assert action.args == ['ipv4', name.all_after('network-ipv4-')] && action.params.len == 0
		}
		if name.starts_with('system-ssh-') {
			verb := name.all_after('system-ssh-')
			assert verb in ['status', 'status-json', 'check', 'start', 'stop', 'reload', 'enable', 'disable']
			assert action.exec == '/usr/sbin/vinix-system' && action.auth == .admin
			assert action.args == ['ssh', verb] && action.params.len == 0 && !action.input
		}
		if action.exec == '/usr/sbin/vinix-security-events' || name.starts_with('system-audit-') {
			verb := name.all_after('system-audit-')
			assert name.starts_with('system-audit-') && verb in ['status', 'status-json', 'flush']
			assert action.exec == '/usr/sbin/vinix-security-events' && action.auth == .admin
			assert action.args == ['--' + verb] && action.params.len == 0 && !action.input
		}
	}
}
