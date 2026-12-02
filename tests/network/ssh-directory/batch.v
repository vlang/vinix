// SPDX-License-Identifier: GPL-2.0-or-later
module main

import tools.sourcecommand

fn (f Fixture) batch_command(name string, input string, trust string) !sourcecommand.Output {
	return f.reconcile_command('batch-${name}', [f.lookup, '--reconcile-batch', 'localhost',
		f.front.str(), '${f.work}/${trust}', base], input)
}

fn (f Fixture) select_batch(name string, account string, input string) !sourcecommand.Output {
	return f.reconcile_command('batch-select-${name}', [f.lookup, '--select-review', account], input)
}

fn refuse_batch(name string, output sourcecommand.Output) ! {
	if output.status == 0 || output.stdout != '' {
		return error('${name} produced a partial or invalid review')
	}
}

fn exercise_snapshot_capture(f Fixture, expected string) !string {
	mixed := f.account_command('capture-mixed', ['ssh-snapshot-batch', 'alice', 'bob',
		'deprovisioned'], '')!
	if mixed.status != 0 || mixed.stdout != expected {
		return error('host batch did not match the individual snapshots in nomination order')
	}
	println('PASS host-snapshot-order-and-identity')

	f.enrolled('capture-local-only', 'local-only', 'local-principal')!
	for label, names in {
		'empty':      []string{}
		'duplicate':  ['alice', 'alice']
		'invalid':    ['alice', 'name/invalid']
		'unknown':    ['alice', 'unknown-account']
		'unenrolled': ['alice', 'unenrolled']
		'non-person': ['alice', 'root']
		'non-mail':   ['alice', 'local-only']
	} {
		result := f.account_command('capture-refuse-${label}', ['ssh-snapshot-batch', ...names], '')!
		if result.status == 0 || result.stdout != '' {
			return error('host snapshot emitted rows for ${label} nominations')
		}
	}
	println('PASS host-snapshot-invalid-batch-emits-nothing')

	mut names := []string{cap: 16}
	mut expected_limit := ''
	for index in 0 .. 16 {
		name := 'capture-${index}'
		names << name
		expected_limit += f.enrolled(name, name, '${name}@example.test')!
	}
	at_limit := f.account_command('capture-limit', ['ssh-snapshot-batch', ...names], '')!
	over_limit := f.account_command('capture-over-limit', ['ssh-snapshot-batch', ...names, 'alice'], '')!
	if at_limit.status != 0 || at_limit.stdout != expected_limit || over_limit.status == 0
		|| over_limit.stdout != '' || !over_limit.stderr.contains('1 to 16 account names') {
		return error('host snapshot failed the 16-account boundary')
	}
	println('PASS host-snapshot-maximum-cardinality')
	return mixed.stdout
}

fn exercise_batch(f Fixture, absent string, expected_absence string) !string {
	alice := f.enrolled('batch-match', 'alice', 'Alice.Cert@example.test')!
	bob := f.enrolled('batch-drift', 'bob', 'previous.bob@example.test')!
	duplicate := f.snapshot('batch-duplicate', 'duplicate')!
	inputs := exercise_snapshot_capture(f, alice + bob + absent)!
	batch := f.batch_command('mixed', inputs, 'ca.pem')!
	if batch.status != 0 || !batch.stdout.starts_with('vinix-ssh-reconciliation-batch\t1\t3\n') {
		return error('mixed batch failed')
	}
	match_review := f.select_batch('match', 'alice', batch.stdout)!
	drift_review := f.select_batch('drift', 'bob', batch.stdout)!
	absent_review := f.select_batch('absent', 'deprovisioned', batch.stdout)!
	if match_review.status != 0 || !match_review.stdout.contains('\nresult\tmatch\ndirectory-principal\tAlice.Cert@example.test\n')
		|| !match_review.stdout.ends_with(alice) || drift_review.status != 0
		|| !drift_review.stdout.contains('\nresult\tdrift\ndirectory-principal\tBob.Cert@example.test\n')
		|| !drift_review.stdout.ends_with(bob) || absent_review.status != 0
		|| absent_review.stdout != expected_absence {
		return error('batch did not preserve each exact review')
	}
	f.refuse_revocation('batch-direct', 'deprovisioned', absent, batch.stdout)!
	f.refuse_revocation('batch-match', 'alice', alice, match_review.stdout)!
	f.refuse_revocation('batch-drift', 'bob', bob, drift_review.stdout)!
	println('PASS batch-exact-results-and-explicit-selection')

	refuse_batch('ambiguous last account', f.batch_command('ambiguous-last', absent + duplicate, 'ca.pem')!)!
	refuse_batch('untrusted CA', f.batch_command('bad-trust', inputs, 'wrong.pem')!)!
	println('PASS batch-failure-discards-earlier-absence')

	refuse_batch('duplicate account', f.batch_command('duplicate-names', alice + alice, 'ca.pem')!)!
	uid_collision := bob.replace('\tbob\t1008\t', '\tbob\t1000\t')
	assert uid_collision != bob
	refuse_batch('duplicate UID', f.batch_command('duplicate-uid', alice + uid_collision, 'ca.pem')!)!
	refuse_batch('oversized snapshot set', f.batch_command('too-many', alice.repeat(17), 'ca.pem')!)!
	refuse_batch('oversized input', f.batch_command('too-large', 'x'.repeat(33 * 1024), 'ca.pem')!)!
	refuse_batch('malformed final snapshot', f.batch_command('malformed-last', absent + 'broken\n', 'ca.pem')!)!
	println('PASS batch-bounded-unique-snapshots')

	prefix := batch.stdout[..batch.stdout.len - absent_review.stdout.len]
	for item in ['missing', 'truncated', 'mixed-provenance', 'contradictory', 'duplicate'] {
		input := match item {
			'truncated' { prefix }
			'mixed-provenance' {
				prefix + absent_review.stdout.replace('base\t${base}', 'base\tdc=other,dc=test')
			}
			'contradictory' {
				prefix + absent_review.stdout.replace('directory-principal\t-', 'directory-principal\tbad@example.test')
			}
			'duplicate' { prefix + match_review.stdout }
			else { batch.stdout }
		}
		account := if item == 'missing' { 'missing' } else { 'alice' }
		refuse_batch(item, f.select_batch(item, account, input)!)!
	}
	println('PASS batch-refuses-incomplete-or-inconsistent-reports')
	return absent_review.stdout
}
