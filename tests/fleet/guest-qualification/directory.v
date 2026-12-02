// SPDX-License-Identifier: GPL-2.0-or-later
module main

import accountcore
import crypto.sha256
import hwhost
import os
import time
import tools.sourcecommand

const directory_authority = 'SHA256:17l6/d0eYT4dFTS7ILvmeQB1U2/CoGfBn24IwpCKDiU'
const other_authority = 'SHA256:AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA'
const ldap_base = 'dc=example,dc=test'
const directory_prompt = 'Vinix administrator password: '

fn (fixture &Fixture) inventory_command(label string, argv []string, passwords []string) !sourcecommand.Output {
	mut child := sourcecommand.spawn_pty(argv, fixture.environment, fixture.work)!
	defer { child.close() or {} }
	mut output := ''
	mut supplied := 0
	mut buffer := []u8{len: 512}
	deadline := time.sys_mono_now() + 45 * time.second
	for time.sys_mono_now() < deadline && !hwhost.interrupted() {
		count := child.read(mut buffer, 100)!
		if count == 0 {
			if !child.settle(2)! || supplied != passwords.len {
				return error('${label} exited without its expected per-host prompts')
			}
			result := sourcecommand.Output{ status: child.poll()!.return_code, stdout: output.replace('\r\n', '\n') }
			fixture.record(label, result)!
			return result
		}
		if count > 0 { output += buffer[..count].bytestr() }
		if output.len > 64 * 1024 || passwords.any(output.contains(it)) {
			return error('${label} produced excessive output or disclosed input')
		}
		if supplied < output.count(directory_prompt) {
			if supplied == passwords.len { return error('${label} asked for an unexpected password') }
			child.write((passwords[supplied] + '\n').bytes())!
			supplied++
		}
	}
	return error('${label} timed out')
}

fn (fixture &Fixture) directory_command(label string, argv []string) !sourcecommand.Output {
	result := sourcecommand.capture(argv, fixture.environment, 20, 128 * 1024, hwhost.interrupted)!
	fixture.record(label, result)!
	return result
}

fn (fixture &Fixture) review_directory(first &Target, second &Target, client string, ldap_port string, trust string) ! {
	inventory := fixture.work + '/inventory.tsv'
	wrong_inventory := fixture.work + '/directory-changed-pin.tsv'
	os.write_file(wrong_inventory, first.inventory(first.key) + second.inventory(first.key[..67] + (if second.key[67] == `A` { 'B' } else { 'A' })))!
	receipt := fixture.work + '/directory-review'
	lookup := ['localhost', ldap_port, trust, ldap_base, first.name, second.name]
	argv := [client, '--review-fleet', inventory, receipt, directory_authority, ...lookup]
	require_status(fixture.directory_command('directory requires foreground approval', argv)!, 1, ['foreground terminal'])!
	require_status(fixture.inventory_command('directory refuses wrong administrator password', argv, [wrong_password])!, 1,
		['first: authenticated inventory failed'])!
	mut wrong_argv := argv.clone()
	wrong_argv[2] = wrong_inventory
	require_status(fixture.inventory_command('directory refuses the second host key', wrong_argv, [test_password, test_password])!, 1,
		['second: authenticated inventory failed (status 255)'])!
	mut untrusted := argv.clone()
	untrusted[7] = os.join_path(os.dir(trust), 'wrong.pem')
	require_status(fixture.inventory_command('directory refuses untrusted LDAP', untrusted, [test_password])!, 1, ['first: alice:'])!
	if os.exists(receipt) { return error('a failed fleet directory review produced a receipt') }
	require_status(fixture.inventory_command('directory reviews both pinned guests', argv, [test_password, test_password])!, 0,
		['Captured 2 host inventories.'])!
	digest := sha256.hexhash(os.read_file(receipt + '/review.tsv')!)
	inspected := fixture.directory_command('inspect directory receipt', [client, '--inspect-fleet', receipt])!
	require_status(inspected, 0, ['Receipt SHA-256 ${digest}', 'SSH authority ${directory_authority}',
		'Pinned host key ssh-ed25519 ${first.key}', 'Pinned host key ssh-ed25519 ${second.key}'])!
	sections := inspected.stdout.split('\n\n')
	if sections.len != 3 || !sections[1].contains('result\tmatch') || !sections[2].contains('result\tdrift')
		|| !sections[1].contains('retired.first@example.test') || !sections[2].contains('retired.second@example.test') {
		return error('directory review lost or mixed host-specific results')
	}
	for target in [first, second] {
		selection := [client, '--select-fleet-review', inventory, receipt, digest, target.name, 'retired']
		selected := fixture.directory_command('select ${target.name} directory absence', selection)!
		require_status(selected, 0, ['Selected retired for ${target.name}'])!
		snapshot := accountcore.parse_ssh_directory_absence(selected.stdout)!
		if snapshot.principal != 'retired.${target.name}@example.test' { return error('selected another host\'s report') }
	}
	require_status(fixture.directory_command('directory refuses changed pin during selection', [client, '--select-fleet-review',
		wrong_inventory, receipt, digest, second.name, 'retired'])!, 1, ['differs from the reviewed inventory entry'])!
	require_status(fixture.directory_command('directory refuses wrong receipt digest', [client, '--select-fleet-review',
		inventory, receipt, '0'.repeat(64), first.name, 'retired'])!, 1, ['differs from the approved SHA-256'])!
	for target in [first, second] {
		require_status(fixture.directory_command('directory refuses withdrawal for ${target.name} alice', [client,
			'--select-fleet-review', inventory, receipt, digest, target.name, 'alice'])!, 1, ['expected one reviewed SSH directory absence report'])!
	}
	empty := fixture.work + '/other-authority-review'
	require_status(fixture.inventory_command('directory filters another user authority', [client, '--review-fleet', inventory,
		empty, other_authority, ...lookup], [test_password, test_password])!, 0, ['Captured 2 host inventories.'])!
	filtered := fixture.directory_command('inspect mismatched authority inventory', [client, '--inspect-fleet', empty])!
	require_status(filtered, 0, ['SSH authority ${other_authority}'])!
	if filtered.stdout.count('No enrollments for this authority') != 2 || filtered.stdout.contains('@example.test') {
		return error('inventory included an enrollment for another authority')
	}
	println('FLEET DIRECTORY PASS two pinned OpenSSH guests, live TLS LDAP, host-bound absence and fail-closed review')
}
