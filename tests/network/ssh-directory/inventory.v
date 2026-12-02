// SPDX-License-Identifier: GPL-2.0-or-later
module main

import os
import tools.sourcecommand

fn (f Fixture) inventory(name string, pin string) !sourcecommand.Output {
	return f.account_command('inventory-${name}', ['ssh-snapshot-inventory', pin], '')
}

fn exercise_inventory(f Fixture) ! {
	empty := f.inventory('empty', enrollment_pin)!
	if empty.status != 0 || empty.stdout != '' { return error('empty authority inventory returned rows') }
	refuse_batch('invalid authority fingerprint', f.inventory('bad-pin', '--root')!)!

	// Publish in a different order from the inventory and directory review.
	bob := f.enrolled('inventory-bob', 'bob', 'previous.bob@example.test')!
	absent := f.enrolled('inventory-departed', 'deprovisioned', 'departed@example.test')!
	alice := f.enrolled('inventory-alice', 'alice', 'Alice.Cert@example.test')!
	keygen := os.find_abs_path_of_executable('ssh-keygen')!
	key := '${f.work}/inventory-other-ca'
	generated := f.reconcile_command('inventory-other-ca', [keygen, '-q', '-t', 'ed25519', '-N', '', '-f', key], '')!
	if generated.status != 0 { return error('could not generate the other fixture authority') }
	listing := f.reconcile_command('inventory-other-pin', [keygen, '-lf', key + '.pub'], '')!
	fields := listing.stdout.fields()
	if listing.status != 0 || fields.len < 2 { return error('could not fingerprint the other fixture authority') }
	other := f.account_command('inventory-other-enroll', ['ssh-enroll', 'local-only', 'local-principal', fields[1]],
		os.read_file(key + '.pub')!)!
	if other.status != 0 { return error('could not enroll the other fixture authority') }
	captured := f.inventory('mixed', enrollment_pin)!
	if captured.status != 0 || captured.stdout != alice + bob + absent {
		return error('authority inventory changed record identity, scope, or order')
	}
	println('PASS inventory-captures-current-authority-in-account-order')

	batch := f.batch_command('inventory', captured.stdout, 'ca.pem')!
	if batch.status != 0 || !batch.stdout.contains('\nresult\tmatch\ndirectory-principal\tAlice.Cert@example.test\n')
		|| !batch.stdout.contains('\nresult\tdrift\ndirectory-principal\tBob.Cert@example.test\n')
		|| !batch.stdout.contains('\nresult\tabsent\ndirectory-principal\t-\n') {
		return error('TLS LDAP reconciliation failed for the discovered enrollments')
	}
	refuse_batch('untrusted directory inventory', f.batch_command('inventory-bad-trust', captured.stdout, 'wrong.pem')!)!
	f.enrolled('inventory-duplicate', 'duplicate', 'one@example.test')!
	ambiguous := f.inventory('ambiguous', enrollment_pin)!
	if ambiguous.status != 0 { return error('could not capture the locally valid ambiguous enrollment') }
	refuse_batch('ambiguous directory inventory', f.batch_command('inventory-ambiguous', ambiguous.stdout, 'ca.pem')!)!
	println('PASS inventory-live-directory-review-fails-closed')

	refuse_batch('directory inventory with local principal', f.inventory('non-mail', fields[1])!)!
	mut names := ['alice', 'bob', 'deprovisioned', 'duplicate', 'local-only']
	for index in 0 .. 13 {
		name := 'capture-${index}'
		names << name
		f.enrolled('inventory-${name}', name, '${name}@example.test')!
		if index == 11 {
			maximum := f.inventory('maximum', enrollment_pin)!
			if maximum.status != 0 || maximum.stdout.count('\n') != 16 {
				return error('authority inventory failed the exact bound')
			}
		}
	}
	refuse_batch('authoritative inventory above the bound', f.inventory('over-limit', enrollment_pin)!)!
	println('PASS inventory-rejects-partial-or-over-limit-capture')
	for name in names {
		cleared := f.account_command('inventory-cleanup-${name}', ['ssh-revoke', name], '')!
		if cleared.status != 0 { return error('could not clear the fixture enrollment for ${name}') }
	}
}
