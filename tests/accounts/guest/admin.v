// SPDX-License-Identifier: GPL-2.0-or-later
module main

import accountcore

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
}
