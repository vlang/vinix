// SPDX-License-Identifier: GPL-2.0-or-later
module main

import os
import tools.sourcecommand

const enrollment_key = 'ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIPxrTfNmMulh28wJPHCbaKjF2/O+n8YBFXthnpOo2hJp\n'
const enrollment_pin = 'SHA256:17l6/d0eYT4dFTS7ILvmeQB1U2/CoGfBn24IwpCKDiU'

fn (f Fixture) reconcile_command(name string, command []string, input string) !sourcecommand.Output {
	path := '${f.work}/reconciliation-input'
	os.write_file(path, input)!
	mut file := os.open(path)!
	defer { file.close() }
	output := sourcecommand.capture_input(command, { 'LC_ALL': 'C' }, file.fd, 20, 8192)!
	os.write_file('${f.results}/reconcile-${name}.log', 'exit=${output.status}\n${output.stdout}${output.stderr}')!
	return output
}

fn (f Fixture) account_command(name string, args []string, input string) !sourcecommand.Output {
	return f.reconcile_command(name, [f.account, '--root', '${f.work}/accounts', ...args], input)
}

fn (f Fixture) enrolled(name string, account string, principal string) !string {
	result := f.account_command('${name}-enroll', ['ssh-enroll', account, principal, enrollment_pin],
		enrollment_key)!
	if result.status != 0 { return error('could not enroll ${account}') }
	return f.snapshot(name, account)
}

fn (f Fixture) snapshot(name string, account string) !string {
	result := f.account_command('${name}-snapshot', ['ssh-snapshot', account], '')!
	if result.status != 0 { return error('could not snapshot ${account}') }
	return result.stdout
}

struct ReconciliationCase {
	name      string
	account   string
	principal string
	host      string = 'localhost'
	trust     string = 'ca.pem'
	base_dn   string = base
	port      u16
	result    string
	report_principal string = '-'
}

fn (f Fixture) query(item ReconciliationCase, snapshot string) !string {
	port := if item.port == 0 { f.front } else { item.port }
	report := f.reconcile_command(item.name, [f.lookup, '--reconcile', item.host, port.str(),
		'${f.work}/${item.trust}', item.base_dn], snapshot)!
	if item.result == '' {
		if report.status == 0 || report.stdout != '' {
			return error('${item.name} produced an actionable directory report')
		}
	} else if report.status != 0 || !report.stdout.contains('\nresult\t${item.result}\ndirectory-principal\t${item.report_principal}\n')
		|| !report.stdout.ends_with(snapshot) {
		return error('${item.name} did not produce the expected reconciliation report')
	}
	return report.stdout
}

fn (f Fixture) refuse_revocation(name string, account string, snapshot string, report string) ! {
	result := f.account_command('${name}-refuse', ['ssh-revoke-reviewed', account], report)!
	if result.status == 0 || f.snapshot('${name}-retained', account)! != snapshot {
		return error('${name} changed an unapproved enrollment')
	}
}

fn exercise_reconciliation(f Fixture) ! {
	root := '${f.work}/accounts'
	os.mkdir_all('${root}/etc/ssh', mode: 0o755)!
	os.mkdir_all('${root}/home/deprovisioned', mode: 0o700)!
	os.write_file('${root}/home/deprovisioned/keep', 'home contents\n')!
	mut passwd := 'root:x:0:0:root:/root:/bin/sh\n'
	mut group := 'root:x:0:\nwheel:x:10:deprovisioned\n'
	mut shadow := 'root:!:::::::\n'
	mut names := ['alice', 'deprovisioned', 'duplicate', 'first', 'multiple', 'missing', 'case',
		'oldalice', 'bob', 'unenrolled', 'local-only']
	for index in 0 .. 16 {
		names << 'capture-${index}'
	}
	for index, name in names {
		uid := 1000 + index
		passwd += '${name}:x:${uid}:${uid}:Fixture:/home/${name}:/bin/sh\n'
		group += '${name}:x:${uid}:\n'
		shadow += '${name}:!:::::::\n'
	}
	os.write_file('${root}/etc/passwd', passwd)!
	os.write_file('${root}/etc/group', group)!
	os.write_file('${root}/etc/shadow', shadow)!
	os.chmod('${root}/etc/shadow', 0o600)!
	exercise_inventory(f)!
	alice := 'Alice.Cert@example.test'
	for item in [
		ReconciliationCase{ name: 'match', account: 'alice', principal: alice, result: 'match', report_principal: alice },
		ReconciliationCase{ name: 'drift', account: 'alice', principal: 'old@example.test', result: 'drift', report_principal: alice },
		ReconciliationCase{ name: 'wrong-ca', account: 'alice', principal: alice, trust: 'wrong.pem' },
		ReconciliationCase{ name: 'wrong-hostname', account: 'alice', principal: alice, host: '127.0.0.1' },
		ReconciliationCase{ name: 'wrong-base', account: 'deprovisioned', principal: 'departed@example.test', base_dn: 'dc=other,dc=test' },
		ReconciliationCase{ name: 'unreachable', account: 'deprovisioned', principal: 'departed@example.test', port: vacant_port()! },
		ReconciliationCase{ name: 'duplicate', account: 'duplicate', principal: 'one@example.test' },
		ReconciliationCase{ name: 'shared-mail', account: 'first', principal: 'shared@example.test' },
		ReconciliationCase{ name: 'multiple-mail', account: 'multiple', principal: 'north@example.test' },
		ReconciliationCase{ name: 'missing-mail', account: 'missing', principal: 'missing@example.test' },
		ReconciliationCase{ name: 'case-folded-uid', account: 'case', principal: 'case@example.test' },
		ReconciliationCase{ name: 'reassigned-mail', account: 'oldalice', principal: alice },
	] {
		snapshot := f.enrolled(item.name, item.account, item.principal)!
		report := f.query(item, snapshot)!
		f.refuse_revocation(item.name, item.account, snapshot, report)!
		println('PASS reconcile-${item.name}')
	}
	original := f.enrolled('absent-original', 'deprovisioned', 'departed@example.test')!
	stale_report := f.query(ReconciliationCase{ name: 'absent-original', result: 'absent' }, original)!
	stale_selection := exercise_batch(f, original, stale_report)!
	restaged := f.enrolled('absent-restaged', 'deprovisioned', 'departed@example.test')!
	f.refuse_revocation('stale', 'deprovisioned', restaged, stale_selection)!
	println('PASS reconcile-stale-after-identical-restage')
	f.query(ReconciliationCase{ name: 'multiple-snapshots' }, restaged + restaged)!
	f.query(ReconciliationCase{ name: 'oversized-snapshot' }, 'x'.repeat(2049))!
	println('PASS reconcile-bounded-input')
	report := f.query(ReconciliationCase{ name: 'absent-current', result: 'absent' }, restaged)!
	read_before := f.snapshot('neighbor-before', 'oldalice')!
	f.refuse_revocation('wrong-target', 'oldalice', read_before, report)!
	f.refuse_revocation('wrong-uid', 'deprovisioned', restaged, report.replace('\t1001\t', '\t1002\t'))!
	f.refuse_revocation('duplicate-report', 'deprovisioned', restaged, report + report)!
	println('PASS reconcile-pinned-target')
	batch := f.batch_command('fresh', restaged, 'ca.pem')!
	selection := f.select_batch('fresh', 'deprovisioned', batch.stdout)!
	if batch.status != 0 || selection.status != 0 || selection.stdout != report {
		return error('current batch selection failed')
	}
	removed := f.account_command('apply', ['ssh-revoke-reviewed', 'deprovisioned'], selection.stdout)!
	status := f.account_command('status-after', ['ssh-status', 'deprovisioned'], '')!
	replayed := f.account_command('replay', ['ssh-revoke-reviewed', 'deprovisioned'], report)!
	if removed.status != 0 || status.status != 0 || status.stdout != 'deprovisioned\t1001\tnot enrolled\n'
		|| replayed.status == 0 || f.snapshot('neighbor-after', 'oldalice')! != read_before
		|| os.read_file('${root}/etc/passwd')! != passwd || os.read_file('${root}/etc/group')! != group
		|| os.read_file('${root}/etc/shadow')! != shadow
		|| os.read_file('${root}/home/deprovisioned/keep')! != 'home contents\n' {
		return error('reviewed revocation did not preserve local account data and neighboring enrollment')
	}
	println('PASS reconcile-apply-preserves-local-account')
}
