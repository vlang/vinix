// SPDX-License-Identifier: GPL-2.0-or-later
module main

import net
import os

fn hosts_fingerprint(reply string) string {
	for line in reply.split_into_lines() {
		if line.starts_with('fingerprint\t') { return line['fingerprint\t'.len..] }
	}
	return ''
}

fn scenario_managed_hosts(mut t Test) {
	db := t.make_accounts()
	alex := must_user(db, 'alex')
	sam := must_user(db, 'sam')
	t.start_authd()
	baseline := '127.0.0.1 localhost\n# this remains locally managed\n192.0.2.8 local.example\n'
	os.write_file('/etc/hosts', baseline) or {
		t.check(false, '${err}')
		return
	}
	os.chmod('/etc/hosts', 0o644) or {
		t.check(false, '${err}')
		return
	}
	host := 'managed-build.example'
	address := '192.0.2.12'
	tool := ['/usr/sbin/vinix-system', 'hosts']
	initial := run([...tool, 'review-set', host, address], '', db, sam)
	fingerprint := hosts_fingerprint(initial.output)
	if !t.check(initial.status == 0 && fingerprint.len == 64, 'ordinary account can review: ${initial.output}') {
		return
	}
	apply := ['/usr/bin/vinix-auth', 'run', 'network-hosts-set', fingerprint, host, address]
	denied := run(apply, sam_password + '\n', db, sam)
	t.check(denied.status != 0 && read_text('/etc/hosts') == baseline, 'ordinary account cannot apply')
	direct := run([...tool, 'apply-set', fingerprint, host, address], '', db, alex)
	t.check(direct.status != 0 && read_text('/etc/hosts') == baseline, 'administrator must use authorization service')
	changed_baseline := baseline + '# changed since the review\n'
	os.write_file('/etc/hosts', changed_baseline) or {
		t.check(false, '${err}')
		return
	}
	stale := run(apply, alex_password + '\n', db, alex)
	t.check(stale.status != 0 && read_text('/etc/hosts') == changed_baseline, 'stale review cannot overwrite new data')
	fresh := run([...tool, 'review-set', host, address], '', db, alex)
	incoming := ['/usr/bin/vinix-auth', 'run', 'network-hosts-set', hosts_fingerprint(fresh.output),
		host, address]
	accepted := run(incoming, alex_password + '\n', db, alex)
	if !t.check(accepted.status == 0, 'administrator can apply a fresh review: ${accepted.output}') {
		return
	}
	resolved := net.lookup_host(host) or { []string{} }
	t.check(address in resolved, 'managed host is resolved by libc: ${resolved}')
	status := run([...tool, 'list'], '', db, sam)
	t.check(status.status == 0 && status.output.contains('host\t${host}\t${address}'), 'ordinary account can inspect effective mapping')
	preview := run([...tool, 'review-remove', host], '', db, alex)
	removed := run(['/usr/bin/vinix-auth', 'run', 'network-hosts-remove',
		hosts_fingerprint(preview.output), host], alex_password + '\n', db, alex)
	t.check(removed.status == 0 && read_text('/etc/hosts') == changed_baseline, 'removing managed mapping preserves rest of hosts file')
	log := read_text('/var/log/vinix/auth.log')
	t.check(log.contains('uid=${alex.uid} run network-hosts-set as alex: exit 0')
		&& log.contains('uid=${alex.uid} run network-hosts-remove as alex: exit 0'), 'audit includes actor and action for each successful change')
}
