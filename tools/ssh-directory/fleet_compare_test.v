// SPDX-License-Identifier: GPL-2.0-or-later
module main

import accountcore
import crypto.sha256
import encoding.base64
import os
import tools.fleet.fleetcore
import tools.sourcecommand

const comparison_source = accountcore.SshDirectorySource{'ldap.example.test:636', 'a'.repeat(64), 'dc=example,dc=test'}
const comparison_authority = 'SHA256:17l6/d0eYT4dFTS7ILvmeQB1U2/CoGfBn24IwpCKDiU'
const other_comparison_authority = 'SHA256:AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA'

fn comparison_host(name string, port int, key_byte u8) fleetcore.Host {
	mut wire := '\x00\x00\x00\x0bssh-ed25519\x00\x00\x00\x20'.bytes()
	wire << []u8{len: 32, init: key_byte}
	return fleetcore.Host{
		name:      name
		address:   '127.0.0.1'
		port:      port
		user:      'admin'
		key:       base64.encode(wire)
		lock_path: '/unused'
	}
}

fn comparison_review(account string, uid u32, result string, directory_principal string, revision string) accountcore.SshDirectoryReview {
	return accountcore.SshDirectoryReview{
		source:    comparison_source
		result:    result
		principal: directory_principal
		snapshot:  accountcore.SshEnrollmentSnapshot{account, uid, '${account}@example.test', comparison_authority, revision.repeat(64)}
	}
}

fn comparison_report(reviews []accountcore.SshDirectoryReview) string {
	return '${batch_review_header}${reviews.len}\n' + reviews.map(it.encode()).join('')
}

fn test_fleet_comparison_reports_only_changes_in_stable_order() ! {
	alpha := comparison_host('alpha', 2201, 0)
	zulu := comparison_host('zulu', 2202, 1)
	alice := comparison_review('alice', 1000, 'match', 'alice@example.test', 'b')
	bob := comparison_review('bob', 1001, 'absent', '-', 'b')
	carol := comparison_review('carol', 1002, 'drift', 'old@example.test', 'b')
	dan := comparison_review('dan', 1003, 'absent', '-', 'b')
	eve := comparison_review('eve', 1004, 'match', 'eve@example.test', 'b')
	previous := FleetReceipt{comparison_authority, comparison_source, [
		FleetEntry{zulu, ''},
		FleetEntry{alpha, comparison_report([eve, dan, alice, carol, bob])},
	]}
	current := FleetReceipt{comparison_authority, comparison_source, [FleetEntry{alpha, comparison_report([
		comparison_review('dan', 1003, 'absent', '-', 'c'),
		comparison_review('carol', 1002, 'drift', 'new@example.test', 'b'),
		eve,
		comparison_review('alice', 1000, 'absent', '-', 'b'),
	])}, FleetEntry{zulu, comparison_report([bob])}]}
	previous_text := previous.encode()
	current_text := current.encode()
	previous_digest := sha256.hexhash(previous_text)
	current_digest := sha256.hexhash(current_text)
	work := sourcecommand.temporary('vinix-fleet-comparison-test')!
	defer {
		os.rmdir_all(work) or {}
	}
	previous_directory := os.join_path(work, 'previous')
	current_directory := os.join_path(work, 'current')
	fleetcore.write_receipt(previous_directory, previous_text)!
	fleetcore.write_receipt(current_directory, current_text)!
	changes := compare_fleet([previous_directory, previous_digest, current_directory, current_digest])!
	assert changes == [
		fleet_changes_header,
		'previous-sha256\t${previous_digest}',
		'current-sha256\t${current_digest}',
		fleet_changes_columns,
		'alpha\talice\tchanged\tmatch\tabsent\talice@example.test\t-\tfalse',
		'alpha\tbob\tremoved\tabsent\t\t-\t\tfalse',
		'alpha\tcarol\tchanged\tdrift\tdrift\told@example.test\tnew@example.test\tfalse',
		'alpha\tdan\tchanged\tabsent\tabsent\t-\t-\ttrue',
		'zulu\tbob\tadded\t\tabsent\t\t-\tfalse',
		'',
	].join('\n')
	unchanged := FleetReceipt{comparison_authority, comparison_source, [
		FleetEntry{alpha, comparison_report([dan, eve, alice, bob, carol])},
		FleetEntry{zulu, ''},
	]}
	assert fleet_changes(previous, unchanged, previous_digest, sha256.hexhash(unchanged.encode()))!.count('\n') == 4
}

fn test_fleet_comparison_rejects_scope_changes() ! {
	host := comparison_host('alpha', 2201, 0)
	source := comparison_source
	entries := [FleetEntry{host, ''}]
	previous := FleetReceipt{comparison_authority, source, entries}
	for invalid, expected in {
		FleetReceipt{comparison_authority, source, [FleetEntry{comparison_host('beta', 2201, 0), ''}]}.encode():                          'different host aliases'
		FleetReceipt{comparison_authority, source, [FleetEntry{comparison_host('alpha', 2201, 1), ''}]}.encode():                         'pinned fleet inventory rows'
		FleetReceipt{other_comparison_authority, source, entries}.encode():                                                               'different SSH user authorities'
		FleetReceipt{comparison_authority, accountcore.SshDirectorySource{source.server, 'd'.repeat(64), source.base}, entries}.encode(): 'different LDAP sources'
	} {
		current := parse_fleet_receipt(invalid)!
		fleet_changes(previous, current, sha256.hexhash(previous.encode()), sha256.hexhash(invalid)) or {
			assert err.msg().contains(expected)
			continue
		}
		assert false, 'compared a receipt with scope changes'
	}
}

fn test_fleet_comparison_requires_approved_receipt_digests() ! {
	work := sourcecommand.temporary('vinix-fleet-comparison-test')!
	defer {
		os.rmdir_all(work) or {}
	}
	directory := os.join_path(work, 'receipt')
	host := comparison_host('alpha', 2201, 0)
	receipt := FleetReceipt{comparison_authority, comparison_source, [FleetEntry{host, ''}]}
	content := receipt.encode()
	digest := sha256.hexhash(content)
	fleetcore.write_receipt(directory, content)!
	assert load_approved_fleet_receipt(directory, digest)!.encode() == content
	for bad_args, reason in {
		['--compare-fleet', directory, 'a'.repeat(64), directory, digest].join('\t'): 'previous receipt: the fleet directory receipt differs'
		['--compare-fleet', directory, digest, directory, 'a'.repeat(64)].join('\t'): 'current receipt: the fleet directory receipt differs'
		['--compare-fleet', directory, digest, directory, ''].join('\t'):             'current receipt: supply an approved receipt SHA-256'
	} {
		run(bad_args.split('\t')) or {
			assert err.msg().contains(reason)
			continue
		}
		assert false, 'compared a receipt without approval'
	}
}
