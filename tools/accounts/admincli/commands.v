// SPDX-License-Identifier: GPL-2.0-or-later
module admincli

pub const auth = '/usr/bin/vinix-auth'
pub const packages = '/usr/bin/vinix-package'

pub struct Command {
pub:
	group      string
	verb       string
	parameters []string
	program    string
	arguments  []string
	approves   bool
}

pub const commands = [
	Command{'services', 'list', [], '/usr/bin/vinix-session', ['--session-control', 'services'], false},
	Command{'services', 'status', [], '/usr/bin/vinix-session', ['--session-control', 'service.status'], false},
	Command{'services', 'logs', ['NAME', 'LINES'], '/usr/bin/vinix-session', ['--service-logs'], false},
	Command{'services', 'start', ['NAME'], auth, ['run', 'session-service-start'], false},
	Command{'services', 'stop', ['NAME'], auth, ['run', 'session-service-stop'], false},
	Command{'services', 'enable', ['NAME'], auth, ['run', 'session-service-enable'], false},
	Command{'services', 'disable', ['NAME'], auth, ['run', 'session-service-disable'], false},
	Command{'services', 'ssh-status', [], auth, ['run', 'system-ssh-status'], false},
	Command{'services', 'ssh-status-json', [], auth, ['run', 'system-ssh-status-json'], false},
	Command{'services', 'ssh-check', [], auth, ['run', 'system-ssh-check'], false},
	Command{'services', 'ssh-start', [], auth, ['run', 'system-ssh-start'], false},
	Command{'services', 'ssh-stop', [], auth, ['run', 'system-ssh-stop'], false},
	Command{'services', 'ssh-reload', [], auth, ['run', 'system-ssh-reload'], false},
	Command{'services', 'ssh-enable', [], auth, ['run', 'system-ssh-enable'], false},
	Command{'services', 'ssh-disable', [], auth, ['run', 'system-ssh-disable'], false},
	Command{'services', 'audit-status', [], auth, ['run', 'system-audit-status'], false},
	Command{'services', 'audit-status-json', [], auth, ['run', 'system-audit-status-json'], false},
	Command{'services', 'audit-flush', [], auth, ['run', 'system-audit-flush'], false},
	Command{'users', 'list', [], auth, ['run', 'account-list'], false},
	Command{'users', 'check', [], auth, ['run', 'account-check'], false},
	Command{'users', 'ssh-inventory', ['SHA256:FINGERPRINT'], auth, ['run', 'account-ssh-inventory'], false},
	Command{'users', 'add', ['NAME', 'FULL-NAME', 'admin|standard'], auth, ['run', '--input',
		'account-add'], false},
	Command{'users', 'remove', ['NAME'], auth, ['run', 'account-remove'], false},
	Command{'users', 'password', ['NAME'], auth, ['run', '--input', 'account-password'], false},
	Command{'users', 'lock', ['NAME', 'on|off'], auth, ['run', 'account-lock'], false},
	Command{'users', 'rename', ['NAME', 'FULL-NAME'], auth, ['run', 'account-rename'], false},
	Command{'users', 'admin', ['NAME', 'on|off'], auth, ['run', 'account-admin'], false},
	Command{'storage', 'mounts', [], '', ['/proc/mounts'], false},
	Command{'storage', 'status', ['DEVICE'], '/usr/sbin/vinix-volume', ['status'], false},
	Command{'storage', 'health', ['DEVICE'], '/usr/sbin/vinix-volume', ['health'], false},
	Command{'storage', 'review-map', ['DEVICE', 'SLOT', 'OFFSET_BYTES', 'LENGTH_BYTES', 'ro|rw'],
		'/usr/sbin/vinix-volume', ['review-map'], false},
	Command{'storage', 'apply-map', ['DEVICE', 'SLOT', 'OFFSET_BYTES', 'LENGTH_BYTES', 'ro|rw', 'FINGERPRINT'],
		auth, ['run', 'storage-map-apply'], false},
	Command{'storage', 'review-grow', ['DEVICE', 'LENGTH_BYTES'], '/usr/sbin/vinix-volume',
		['review-grow'], false},
	Command{'storage', 'apply-grow', ['DEVICE', 'LENGTH_BYTES', 'FINGERPRINT'], auth,
		['run', 'storage-grow-apply'], false},
	Command{'storage', 'review-remove', ['DEVICE'], '/usr/sbin/vinix-volume', ['review-remove'], false},
	Command{'storage', 'apply-remove', ['DEVICE', 'FINGERPRINT'], auth, ['run', 'storage-remove-apply'], false},
	Command{'network', 'status', [], '', ['/proc/net/dev'], false},
	Command{'network', 'interfaces', [], '/usr/sbin/vinix-system', ['interfaces'], false},
	Command{'network', 'routes', [], '/usr/sbin/vinix-system', ['routes'], false},
	Command{'network', 'hostname', ['NAME'], auth, ['run', 'hostname-set'], false},
	Command{'network', 'ipv4-gateway', [], '/usr/sbin/vinix-system', ['ipv4', 'gateway'], false},
	Command{'network', 'ipv4-gateway-review', ['ADDRESS'], '/usr/sbin/vinix-system', ['ipv4', 'gateway-review'], false},
	Command{'network', 'ipv4-gateway-apply', ['FINGERPRINT', 'ADDRESS'], auth, ['run', 'network-ipv4-gateway'], false},
	Command{'network', 'ipv4-profile', [], '/usr/sbin/vinix-system', ['ipv4', 'profile'], false},
	Command{'network', 'ipv4-profile-review', ['ADDRESS/PREFIX,GATEWAY'], '/usr/sbin/vinix-system', ['ipv4', 'profile-review'], false},
	Command{'network', 'ipv4-profile-apply', ['FINGERPRINT', 'ADDRESS/PREFIX,GATEWAY'], auth, ['run', 'network-ipv4-profile'], false},
	Command{'network', 'ipv4-profile-trial', ['FINGERPRINT', 'ADDRESS/PREFIX,GATEWAY', 'SECONDS'], auth, ['run', 'network-ipv4-profile-trial'], false},
	Command{'network', 'ipv4-profile-trial-status', [], auth, ['run', 'network-ipv4-profile-trial-status'], false},
	Command{'network', 'ipv4-profile-trial-status-json', [], auth, ['run', 'network-ipv4-profile-trial-status-json'], false},
	Command{'network', 'ipv4-profile-confirm', ['FINGERPRINT'], auth, ['run', 'network-ipv4-profile-confirm'], false},
	Command{'network', 'ipv4-profile-cancel', ['FINGERPRINT'], auth, ['run', 'network-ipv4-profile-cancel'], false},
	Command{'network', 'dns', [], '/usr/sbin/vinix-system', ['dns', 'status'], false},
	Command{'network', 'dns-review-static', ['SERVERS'], '/usr/sbin/vinix-system', ['dns', 'review-static'], false},
	Command{'network', 'dns-apply-static', ['FINGERPRINT', 'SERVERS'], auth, ['run', 'network-dns-static'], false},
	Command{'network', 'dns-review-dhcp', [], '/usr/sbin/vinix-system', ['dns', 'review-dhcp'], false},
	Command{'network', 'dns-apply-dhcp', ['FINGERPRINT'], auth, ['run', 'network-dns-dhcp'], false},
	Command{'network', 'hosts', [], '/usr/sbin/vinix-system', ['hosts', 'list'], false},
	Command{'network', 'hosts-review-set', ['HOST', 'ADDRESS'], '/usr/sbin/vinix-system', ['hosts',
		'review-set'], false},
	Command{'network', 'hosts-review-remove', ['HOST'], '/usr/sbin/vinix-system', ['hosts',
		'review-remove'], false},
	Command{'network', 'hosts-apply-set', ['FINGERPRINT', 'HOST', 'ADDRESS'], auth, ['run',
		'network-hosts-set'], false},
	Command{'network', 'hosts-apply-remove', ['FINGERPRINT', 'HOST'], auth, ['run',
		'network-hosts-remove'], false},
	Command{'updates', 'status', [], '', [], false},
	Command{'updates', 'status-json', [], '', [], false},
	Command{'updates', 'trial-receipt', ['CHALLENGE'], '', [], false},
	Command{'updates', 'installed-receipt', ['CHALLENGE'], '', [], false},
	Command{'updates', 'installed-ready', ['CHALLENGE'], '', [], false},
	Command{'updates', 'list', [], packages, ['--json', 'updates'], false},
	Command{'updates', 'review-upgrade', [], packages, ['--json', 'review', 'upgrade'], false},
	Command{'updates', 'apply-upgrade', ['FINGERPRINT'], packages, ['apply'], true},
	Command{'policy', 'show', [], packages, ['policy'], false},
	Command{'policy', 'review', ['FILE'], packages, ['policy-review'], false},
	Command{'policy', 'apply', ['FINGERPRINT', 'FILE'], packages, ['policy-apply'], true},
	Command{'diagnostics', 'show', [], '/usr/bin/vinix-diagnostics', ['show'], false},
	Command{'diagnostics', 'tail', ['N'], '/usr/bin/vinix-diagnostics', ['tail'], false},
	Command{'diagnostics', 'boots', [], '/usr/bin/vinix-diagnostics', ['boots'], false},
	Command{'diagnostics', 'export', [], '/usr/bin/vinix-diagnostics', ['export'], false},
	Command{'diagnostics', 'export-last', ['N'], '/usr/bin/vinix-diagnostics', ['export', '--last'], false},
	Command{'diagnostics', 'follow', ['SECONDS'], '/usr/bin/vinix-diagnostics', ['follow'], false},
	Command{'diagnostics', 'desktop-health', [], '/usr/bin/vinix-session', ['--desktop-health'], false},
	Command{'diagnostics', 'desktop-health-receipt', ['CHALLENGE'], '/usr/bin/vinix-session', [
		'--desktop-health-receipt'], false},
	Command{'diagnostics', 'inspect', ['PID'], '/usr/bin/vinix-diagnostics', ['inspect'], false},
	Command{'diagnostics', 'observe', ['PID', 'SECONDS'], '/usr/bin/vinix-diagnostics', ['observe'], false},
	Command{'diagnostics', 'stack', ['PID'], '/usr/bin/vinix-diagnostics', ['stack'], false},
	Command{'diagnostics', 'failures', [], '/usr/bin/vinix-diagnostics', ['failures'], false},
	Command{'diagnostics', 'export-failures', [], '/usr/bin/vinix-diagnostics', ['export-failures'], false},
	Command{'diagnostics', 'crashes', [], '/usr/bin/vinix-diagnostics', ['crashes'], false},
	Command{'diagnostics', 'export-crashes', [], '/usr/bin/vinix-diagnostics', ['export-crashes'], false},
]

pub fn (command Command) usage() string {
	return ([command.group, command.verb, ...command.parameters]).join(' ')
}

pub fn find(args []string) !Command {
	if args.len >= 2 {
		for command in commands {
			if args[0] != command.group || args[1] != command.verb { continue }
			if args.len != command.parameters.len + 2 {
				return error('usage: vinix-admin ' + command.usage())
			}
			return command
		}
	}
	return error('unknown command. Run vinix-admin help.')
}

pub fn (command Command) argv(tail []string, root bool) []string {
	mut result := []string{}
	if command.approves && !root { result << 'admin' }
	result << command.arguments
	result << tail
	if command.group == 'updates' && command.verb == 'apply-upgrade' { result << 'upgrade' }
	return result
}
