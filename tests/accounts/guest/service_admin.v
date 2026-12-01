// SPDX-License-Identifier: GPL-2.0-or-later
module main

import os
import sessioncore

fn service_admin_worker() {
	os.write_file('/home/sam/service-admin-worker-owner', C.getuid().str()) or { exit(1) }
	idle()
}

fn scenario_service_admin(mut t Test) {
	db := t.make_accounts()
	owner := must_user(db, 'sam')
	sessioncore.make_runtime_directory(owner) or {
		t.check(false, 'ordinary runtime directory: ${err}')
		return
	}
	t.start_authd()
	result := run(['/usr/bin/service-admin-fixture'], sam_password + '\n', db, owner)
	if !t.check(result.status == 0, 'ordinary terminal service lifecycle and persistence: ${result.output}') {
		return
	}
	log := read_text('/var/log/vinix/auth.log')
	for operation in ['start', 'stop', 'enable', 'disable'] {
		t.check(log.contains('uid=${owner.uid} run session-service-${operation} as sam: exit 0'),
			'authenticated service ${operation} audit record')
	}
	t.check(log.contains('uid=${owner.uid} run session-service-start: denied: wrong password'),
		'denied service start audit record')
	t.check(!log.contains(sam_password), 'service audit does not record passwords')
}
