// SPDX-License-Identifier: GPL-2.0-or-later
module main

import accountcore
import os

const admin_program = '/usr/bin/vinix-admin'

fn scenario_admin(mut t Test) {
	db := t.make_accounts()
	alex := must_user(db, 'alex')
	sam := must_user(db, 'sam')
	t.start_authd()

	help := run([admin_program, 'help', 'network'], '', db, sam)
	t.check(help.status == 0 && help.output.contains('network hostname NAME')
		&& !help.output.contains('users lock'), 'scoped help for an ordinary account: ${help.output}')
	invalid := run([admin_program, 'users', 'list', '--root', '/tmp'], '', db, sam)
	t.check(invalid.status == 2, 'extra account arguments rejected before dispatch')
	network := run([admin_program, 'network', 'status'], '', db, sam)
	t.check(network.status == 0 && network.output.contains('Receive'), 'read-only network snapshot: ${network.output}')

	denied := run([admin_program, 'users', 'lock', 'alex', 'on'], sam_password + '\n', db, sam)
	t.check(denied.status != 0 && denied.output.contains('not permitted'), 'standard account cannot lock an administrator: ${denied.output}')
	checked := run([admin_program, 'users', 'check'], alex_password + '\n', db, alex)
	t.check(checked.status == 0 && checked.output.contains('account database is consistent'), 'authenticated account check: ${checked.output}')
	locked := run([admin_program, 'users', 'lock', 'sam', 'on'], alex_password + '\n', db, alex)
	t.check(locked.status == 0, 'authenticated account lock: ${locked.output}')
	shadow := load_db().shadow('sam') or { accountcore.Shadow{} }
	t.check(accountcore.is_locked(shadow.hash), 'account database reflects the lock')
	listed := run([admin_program, 'users', 'list'], '', none, none)
	t.check(listed.status == 0 && listed.output.contains('standard\tlocked\tSam Example'), 'root sees locked state: ${listed.output}')
	hostname := run([admin_program, 'network', 'hostname', 'vinix-admin-test'], alex_password + '\n', db, alex)
	t.check(hostname.status == 0 && read_text('/etc/hostname') == 'vinix-admin-test\n', 'authenticated hostname change: ${hostname.output}')

	audit := read_text('/var/log/vinix/auth.log')
	for action in ['account-check', 'account-lock', 'hostname-set'] {
		t.check(audit.contains('uid=${alex.uid} run ${action} as alex: exit 0'), 'audit attributes ${action} to the administrator')
	}
	t.check(!audit.contains(alex_password) && !audit.contains(sam_password), 'audit omits credentials')
	qualify_auth_log(mut t, db, sam) or { t.check(false, 'auth log fixture: ${err.msg()}') }
}

fn qualify_auth_log(mut t Test, db accountcore.Database, sam accountcore.User) ! {
	log := '/var/log/vinix/auth.log'
	recent := 'most recent complete legacy entry\n'
	os.write_file(log, 'x'.repeat(256 * 1024) + '\n' + recent + 'incomplete entry')!
	checked := run([admin_program, 'users', 'check'], '', none, none)
	t.check(checked.status == 0, 'authentication daemon serves after migrating an oversized log')
	t.check(read_text(log + '.1') == recent && mode_of(log + '.1') == 0o600,
		'oversized log keeps the newest complete lines in the private previous file')
	t.check(read_text(log).contains('uid=0 run account-check as root: exit 0') && mode_of(log) == 0o600,
		'the current file contains the new attributed decision')
	for path in [log, log + '.1', log + '.lock'] {
		t.check(probe(['read', path], db, sam).output.starts_with('errno'),
			'an ordinary account cannot read ${path}')
	}
	victim := '/tmp/auth-log-fixture'
	os.write_file(victim, 'unchanged\n')!
	os.chmod(victim, 0o600)!
	os.rm(log)!
	os.symlink(victim, log)!
	hostname := run([admin_program, 'network', 'hostname', 'vinix-audit-sink-test'], '', none, none)
	t.check(hostname.status == 0 && read_text(victim) == 'unchanged\n',
		'a substituted symlink cannot redirect the file or stop administration')
	t.check(read_text('/proc/security_events').contains('auth:run_hostname-set_as_root:exit_0'),
		'the kernel receives the decision when the file is unavailable')
}
