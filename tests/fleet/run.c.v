// SPDX-License-Identifier: GPL-2.0-or-later
module main

import crypto.sha256
import encoding.base64
import os
import time
import tools.packages.pkgprotocol
import tools.sourcecommand
import x.json2

#include <unistd.h>

fn C.isatty(int) int

const fixture_pin = '"architecture":"aarch64","repository":"organization","public_key":"' + 'c'.repeat(64) + '","minimum_sequence":1,"metadata_sha256":"' + 'd'.repeat(64) + '"'
const fixture_lock = '{"format":2,"architecture":"aarch64","packages":["editor"],"locked":[{"id":"editor","version":"1.2.3",' + fixture_pin + '},{"id":"runtime","version":"2.3.4",' + fixture_pin + '}]}\n'
const lock_location = '/home/alex/approved.json'

fn public_key(byte u8) string {
	mut wire := '\x00\x00\x00\x0bssh-ed25519\x00\x00\x00\x20'.bytes()
	wire << []u8{len: 32, init: byte}
	return base64.encode(wire)
}

fn review_reply(name string) pkgprotocol.Review {
	return pkgprotocol.Review{
		format:       2
		architecture: 'aarch64'
		operation:    'deploy-add'
		fingerprint:  (if name == 'first' { 'a' } else { 'b' }).repeat(64)
		generation:   2
		names:        ['editor']
		requested:    ['editor']
		rows:         [pkgprotocol.ReviewPackage{
			id:           'editor'
			name:         'Editor workbench'
			version:      '1.2.3'
			architecture: 'aarch64'
			kind:         'native'
			repository:   'organization'
			public_key:   'c'.repeat(64)
			license:      'MIT'
			action:       'install'
			requested:    true
		}]
		disk_needed:  4096
	}
}

fn audit_reply(digest string, drift bool, mode string) pkgprotocol.DeploymentAudit {
	mut rows := [pkgprotocol.DeploymentAuditRow{
		id:                'editor'
		status:            if drift { 'missing' } else { 'match' }
		expected_version:  '1.2.3'
		installed_version: if drift { '' } else { '1.2.3' }
	}]
	if mode != 'missing-dependency' {
		version := if mode == 'wrong-dependency' { '3.4.5' } else { '2.3.4' }
		rows << pkgprotocol.DeploymentAuditRow{id: 'runtime', status: 'match',
			expected_version: version, installed_version: version}
	}
	return pkgprotocol.DeploymentAudit{
		format:            1
		generation:        3
		architecture:      'aarch64'
		deployment_sha256: digest
		matches:           !drift
		rows: rows
	}
}

fn check(value bool, message string) ! {
	if !value { return error(message) }
}

fn fake_ssh(args []string) !int {
	separator := args.index('--')
	check(separator > 0 && args.len >= separator + 5, 'missing SSH destination or remote command')!
	options := args[..separator]
	destination, program, command := args[separator + 1], args[separator + 2], args[separator + 3..]
	check(destination in ['127.0.0.1', '127.0.0.2']! && program == '/usr/bin/vinix-package',
		'nonfixture destination or unsupported package entry point')!
	name := if destination == '127.0.0.1' { 'first' } else { 'second' }
	port := if name == 'first' { '2201' } else { '2202' }
	check(options[..8] == ['-F', '/dev/null', '-S', 'none', '-p', port, '-l', 'alex'],
		'missing direct SSH connection parameters')!
	for setting in ['BatchMode=yes', 'StrictHostKeyChecking=yes', 'HostKeyAlgorithms=ssh-ed25519',
		'HostKeyAlias=vinix-fleet-${name}', 'GlobalKnownHostsFile=none', 'UpdateHostKeys=no',
		'ClearAllForwardings=yes', 'ForwardAgent=no', 'ForwardX11=no'] {
		check(setting in options, 'missing SSH option ${setting}')!
	}
	pins := options.filter(it.starts_with('UserKnownHostsFile="'))
	check(pins.len == 1 && pins[0].ends_with('"'), 'missing temporary pin file')!
	known_hosts := os.read_file(pins[0].all_after('="').trim_right('"'))!
	wire := public_key(if name == 'first' { `a` } else { `b` })
	check(known_hosts.contains('vinix-fleet-${name} ssh-ed25519 ${wire}\n'), 'missing reviewed host key')!
	mut log := os.open_append(os.getenv('VINIX_FLEET_FIXTURE_LOG'))!
	defer { log.close() }
	log.writeln(json2.encode(args))!
	digest := sha256.hexhash(fixture_lock)
	mode := os.getenv('VINIX_FLEET_FIXTURE_MODE')
	if command[0] == '--json' {
		check(options.contains('-T') && options.contains('-n') && !options.contains('-t'), 'read unexpectedly uses a terminal')!
		if command == ['--json', 'deployment-add-review', lock_location, digest] {
			if mode == 'refuse-review' && name == 'second' { return 255 }
			mut review := review_reply(name)
			if mode == 'wrong-review' {
				review = pkgprotocol.Review{ ...review, operation: 'deploy' }
			}
			println(json2.encode(review))
			return 0
		}
		if command == ['--json', 'deployment-add-audit', lock_location, digest] {
			if mode == 'failed-audit' && name == 'first' { return 255 }
			if mode == 'failed-save' && name == 'second' { return 255 }
			drift := name == 'second' && mode != 'all-match'
			println(json2.encode(audit_reply(if mode == 'wrong-audit' {
				'e'.repeat(64)
			} else {
				digest
			}, drift, if name == 'second' { mode } else { '' })))
			return if drift { 3 } else { 0 }
		}
	}
	if command == ['admin', 'deployment-add-apply', review_reply(name).fingerprint, lock_location,
		digest] {
		check(options.contains('-t') && !options.contains('-n') && C.isatty(0) == 1 && C.isatty(1) == 1,
			'administrator action did not inherit its terminal')!
		return if mode == 'failed-apply' || mode == 'failed-${name}' { 255 } else { 0 }
	}
	return error('unexpected package command')
}

fn capture(fleet string, args []string, env map[string]string) !sourcecommand.Output {
	return sourcecommand.capture([fleet, ...args], env, 15, 64 * 1024, unsafe { nil })
}

fn capture_terminal(fleet string, args []string, env map[string]string, work string) !sourcecommand.Output {
	mut child := sourcecommand.spawn_pty([fleet, ...args], env, work)!
	defer { child.close() or {} }
	mut output := ''
	mut buffer := []u8{len: 512}
	deadline := time.sys_mono_now() + 15 * time.second
	for time.sys_mono_now() < deadline {
		count := child.read(mut buffer, 100)!
		if count == 0 {
			check(child.settle(1)!, 'terminal fixture did not exit')!
			return sourcecommand.Output{ status: child.poll()!.return_code, stdout: output }
		}
		if count > 0 { output += buffer[..count].bytestr() }
		check(output.len <= 64 * 1024, 'excess terminal output')!
	}
	return error('terminal fixture timed out')
}

fn calls(log string) !int {
	if !os.exists(log) { return 0 }
	return os.read_lines(log)!.len
}

struct ComparedPackageState {
	status string
	installed_version string
	differences []string
}

struct ComparedPackage {
	id string
	change string
	previous ComparedPackageState
	current ComparedPackageState
}

struct ComparedHost {
	host string
	previous_generation u64
	current_generation u64
	changes []ComparedPackage
}

struct ComparedAudit {
	format int
	current_matches bool
	hosts []ComparedHost
}

fn qualify_audit_comparison(fleet string, work string, approved string, log string, env map[string]string) ! {
	previous := work + '/saved-audit'
	current := work + '/later-audit'
	deployment := work + '/lock.json'
	os.mkdir(current, mode: 0o700)!
	before := os.read_file(previous + '/audit.tsv')!
	old_pin := sha256.hexhash(before)
	lock_pin := sha256.hexhash(fixture_lock)
	lines := before.trim_right('\n').split('\n')
	fields := lines.last().split('\t')
	host_row := fields[..6].join('\t')
	// Capture ordering is independent of host selection order in the comparison.
	after := [lines[0], lines[1], host_row + '\t' + base64.encode_str(json2.encode(audit_reply(lock_pin,
		false, ''))), lines[2]].join('\n') + '\n'
	new_pin := sha256.hexhash(after)
	path := current + '/audit.tsv'
	os.write_file(path, after)!
	baseline_calls := calls(log)!
	resolved := capture(fleet, ['compare-audit', previous, old_pin, current, new_pin, deployment], env)!
	check(resolved.status == 0 && resolved.stderr == '', 'resolved audit comparison: ${resolved.stderr}')!
	comparison := json2.decode[ComparedAudit](resolved.stdout)!
	check(comparison.format == 1 && comparison.current_matches
		&& comparison.hosts.map(it.host) == ['first', 'second']
		&& comparison.hosts.all(it.previous_generation == 3 && it.current_generation == 3)
		&& comparison.hosts[0].changes.len == 0 && comparison.hosts[1].changes.len == 1,
		'comparison lost host identity, order, generation or coverage')!
	row := comparison.hosts[1].changes[0]
	check(row.id == 'editor' && row.change == 'resolved' && row.previous.status == 'missing'
		&& row.current.installed_version == '1.2.3', 'missing package was not resolved')!
	check(resolved == capture(fleet, ['compare-audit', previous, old_pin, current, new_pin, deployment], env)!,
		'comparison output was nondeterministic')!
	introduced := capture(fleet, ['compare-audit', current, new_pin, previous, old_pin, deployment], env)!
	other := json2.decode[ComparedAudit](introduced.stdout)!
	check(introduced.status == 3 && !other.current_matches && other.hosts[1].changes.len == 1
		&& other.hosts[1].changes[0].change == 'introduced', 'reverse comparison did not introduce drift')!
	same := capture(fleet, ['compare-audit', previous, old_pin, previous, old_pin, deployment], env)!
	check(same.status == 3 && json2.decode[ComparedAudit](same.stdout)!.hosts.all(it.changes.len == 0),
		'unchanged drift was reported as a change')!
	report := audit_reply(lock_pin, true, '')
	mut drifted_rows := report.rows.clone()
	drifted_rows[0] = pkgprotocol.DeploymentAuditRow{...report.rows[0], status: 'changed',
		installed_version: '1.1.0', differences: ['version']}
	version_row := host_row + '\t' + base64.encode_str(json2.encode(pkgprotocol.DeploymentAudit{...report, rows: drifted_rows}))
	version_only := [lines[0], lines[1], lines[2], version_row].join('\n') + '\n'
	drifted_rows[0] = pkgprotocol.DeploymentAuditRow{...drifted_rows[0], differences: ['metadata_sha256', 'version']}
	metadata_row := host_row + '\t' + base64.encode_str(json2.encode(pkgprotocol.DeploymentAudit{...report, rows: drifted_rows}))
	varied := [lines[0], lines[1], lines[2], metadata_row].join('\n') + '\n'
	local := work + '/version-audit'
	os.mkdir(local, mode: 0o700)!
	os.write_file(local + '/audit.tsv', version_only)!
	os.write_file(path, varied)!
	changed := capture(fleet, ['compare-audit', local, sha256.hexhash(version_only), current,
		sha256.hexhash(varied), deployment], env)!
	changed_hosts := json2.decode[ComparedAudit](changed.stdout)!.hosts
	check(changed.status == 3 && changed_hosts[1].changes.len == 1
		&& changed_hosts[1].changes[0].change == 'changed'
		&& changed_hosts[1].changes[0].current.differences == ['metadata_sha256', 'version'],
		'comparison ignored metadata-only changes in remaining drift')!
	for pin in ['', new_pin] {
		refused := capture(fleet, ['compare-audit', previous, old_pin, current, pin, deployment], env)!
		check(refused.status == 1 && refused.stdout == '', 'comparison accepted a missing or stale audit pin')!
	}
	omission := host_row + '\t' + base64.encode_str(json2.encode(audit_reply(lock_pin, false, 'missing-dependency')))
	for invalid, message in {
		after.replace(approved, 'f'.repeat(64)): 'different approved fleet receipts'
		after.replace(lock_pin, 'f'.repeat(64)): 'different architectures or deployment locks'
		after.replace(public_key(`b`), public_key(`c`)): 'pinned fleet inventory rows'
		lines[..3].join('\n') + '\n': 'different host aliases'
		[lines[0], lines[1], lines[2], omission].join('\n') + '\n': 'complete locked package set'
	} {
		os.write_file(path, invalid)!
		refused := capture(fleet, ['compare-audit', previous, old_pin, current, sha256.hexhash(invalid), deployment], env)!
		check(refused.status == 1 && refused.stdout == '' && refused.stderr.contains(message),
			'audit comparison did not refuse ${message}: ${refused.stderr}')!
	}
	os.write_file(path, after)!
	os.write_file(deployment, fixture_lock + ' ')!
	wrong_lock := capture(fleet, ['compare-audit', previous, old_pin, current, new_pin, deployment], env)!
	os.write_file(deployment, fixture_lock)!
	check(wrong_lock.status == 1 && wrong_lock.stdout == '' && wrong_lock.stderr.contains('local deployment lock differs')
		&& calls(log)! == baseline_calls, 'offline comparison accepted changed lock bytes or reached SSH')!
}

struct ComparedProposalState {
	action string
	version string
	installed_version string
	permissions []string
	installed_permissions_known bool
	installed_permissions []string
}

struct ComparedProposalRow {
	id string
	change string
	previous ?ComparedProposalState
	current ?ComparedProposalState
}

struct ComparedProposalHost {
	host string
	previous_generation u64
	current_generation u64
	previous_fingerprint string
	current_fingerprint string
	changes []ComparedProposalRow
}

struct ComparedProposals {
	format int
	architecture string
	lock_sha256 string
	previous_review_sha256 string
	current_review_sha256 string
	hosts []ComparedProposalHost
}

fn comparison_proposal(name string, current bool) pkgprotocol.Review {
	base := review_reply(name)
	permissions := if current { ['files', 'network'] } else { ['network', 'files'] }
	mut editor := pkgprotocol.ReviewPackage{...base.rows[0], permissions: permissions}
	mut runtime := pkgprotocol.ReviewPackage{...editor, id: 'runtime', name: 'Runtime', version: '2.3.4',
		requested: false, action: 'update', installed_version: '2.0.0', permissions: ['network'],
		installed_permissions_known: true, installed_permissions: ['files']}
	mut rows := []pkgprotocol.ReviewPackage{}
	if name == 'first' {
		preserved := pkgprotocol.ReviewPackage{...editor, id: if current { 'extra' } else { 'carry' },
			name: 'Preserved dependency', requested: false, action: 'keep', installed_version: editor.version}
		rows << preserved
		if current {
			editor = pkgprotocol.ReviewPackage{...editor, action: 'update', installed_version: '1.1.0'}
			runtime = pkgprotocol.ReviewPackage{...runtime, installed_permissions: ['audio']}
		}
	}
	rows << editor
	rows << runtime
	rows.sort(a.id < b.id)
	return pkgprotocol.Review{...base, rows: rows, generation: if current { u64(3) } else { base.generation },
		fingerprint: if current { 'd'.repeat(64) } else { base.fingerprint }}
}

fn receipt_review_row(line string, review pkgprotocol.Review) string {
	fields := line.split('\t')
	return fields[..6].join('\t') + '\t' + base64.encode_str(json2.encode(review))
}

fn qualify_review_comparison(fleet string, work string, log string, env map[string]string) ! {
	previous, current, deployment := work + '/previous-proposal', work + '/current-proposal', work + '/lock.json'
	os.mkdir(previous, mode: 0o700)!
	os.mkdir(current, mode: 0o700)!
	lines := os.read_lines(work + '/receipt/review.tsv')!
	final_first := comparison_proposal('first', true)
	first := receipt_review_row(lines[2], final_first)
	second := receipt_review_row(lines[3], comparison_proposal('second', true))
	before := [lines[0], lines[1], receipt_review_row(lines[2], comparison_proposal('first', false)),
		receipt_review_row(lines[3], comparison_proposal('second', false))].join('\n') + '\n'
	after := [lines[0], lines[1], second, first].join('\n') + '\n'
	os.write_file(previous + '/review.tsv', before)!
	path := current + '/review.tsv'
	os.write_file(path, after)!
	old_pin, new_pin := sha256.hexhash(before), sha256.hexhash(after)
	args := ['compare-reviews', previous, old_pin, current, new_pin, deployment]
	baseline_calls := calls(log)!
	mut offline := env.clone()
	offline['PATH'] = work + '/offline'
	os.mkdir(offline['PATH'])!
	result := capture(fleet, args, offline)!
	check(result.status == 3 && result.stderr == '', 'proposal comparison failed: ${result.stderr}')!
	comparison := json2.decode[ComparedProposals](result.stdout)!
	check(comparison.format == 1 && comparison.architecture == 'aarch64'
		&& comparison.lock_sha256 == sha256.hexhash(fixture_lock)
		&& comparison.previous_review_sha256 == old_pin && comparison.current_review_sha256 == new_pin
		&& comparison.hosts.map(it.host) == ['first', 'second']
		&& comparison.hosts.all(it.previous_generation == 2 && it.current_generation == 3
			&& it.previous_fingerprint != it.current_fingerprint), 'proposal comparison lost capture identity')!
	changes := comparison.hosts[0].changes
	check(changes.map(it.id) == ['carry', 'editor', 'extra', 'runtime']
		&& changes.map(it.change) == ['omitted', 'changed', 'added', 'changed']
		&& comparison.hosts[1].changes.len == 0, 'proposal comparison reported wrong row changes')!
	check(changes[0].current == none && changes[3].previous != none && changes[2].previous == none,
		'proposal comparison lost an absent package state')!
	old_editor := changes[1].previous or { return error('old editor review state is missing') }
	new_editor := changes[1].current or { return error('new editor review state is missing') }
	old_runtime := changes[3].previous or { return error('old runtime review state is missing') }
	new_runtime := changes[3].current or { return error('new runtime review state is missing') }
	check(old_editor.action == 'install' && new_editor.action == 'update' && new_editor.version == '1.2.3'
		&& new_editor.installed_version == '1.1.0' && new_editor.permissions == ['files', 'network']
		&& old_runtime.permissions == new_runtime.permissions && old_runtime.installed_permissions_known
		&& new_runtime.installed_permissions_known && old_runtime.installed_permissions == ['files']
		&& new_runtime.installed_permissions == ['audio'], 'proposal comparison lost actions, versions or permissions')!
	check(result == capture(fleet, args, offline)!, 'proposal comparison output was nondeterministic')!
	same := capture(fleet, ['compare-reviews', previous, old_pin, previous, old_pin, deployment], offline)!
	check(same.status == 0 && json2.decode[ComparedProposals](same.stdout)!.hosts.all(it.changes.len == 0),
		'identical proposal had row differences')!
	os.write_file(work + '/proposal-comparison.json', result.stdout)!
	os.write_file(work + '/proposal-comparison-identical.json', same.stdout)!
	for pin in ['', old_pin] {
		refused := capture(fleet, ['compare-reviews', previous, old_pin, current, pin, deployment], offline)!
		check(refused.status == 1 && refused.stdout == '', 'proposal comparison accepted a missing or stale pin')!
	}
	missing := receipt_review_row(lines[2], pkgprotocol.Review{...final_first, rows: final_first.rows.filter(it.id != 'runtime')})
	mut wrong_rows := final_first.rows.clone()
	wrong_rows[wrong_rows.len - 1] = pkgprotocol.ReviewPackage{...wrong_rows.last(), version: '9.9.9'}
	wrong_version := receipt_review_row(lines[2], pkgprotocol.Review{...final_first, rows: wrong_rows})
	for invalid, message in {
		after.replace(sha256.hexhash(fixture_lock), 'e'.repeat(64)): 'different architectures, deployment locks or requested roots'
		after.replace(public_key(`b`), public_key(`c`)): 'pinned fleet inventory rows'
		[lines[0], lines[1], first].join('\n') + '\n': 'different host aliases'
		[lines[0], lines[1], second, missing].join('\n') + '\n': 'complete locked package set'
		[lines[0], lines[1], second, wrong_version].join('\n') + '\n': 'complete locked package set'
	} {
		os.write_file(path, invalid)!
		refused := capture(fleet, ['compare-reviews', previous, old_pin, current, sha256.hexhash(invalid), deployment], offline)!
		check(refused.status == 1 && refused.stdout == '' && refused.stderr.contains(message),
			'proposal comparison did not refuse ${message}: ${refused.stderr}')!
	}
	os.write_file(path, after)!
	os.write_file(deployment, fixture_lock + ' ')!
	wrong_lock := capture(fleet, args, offline)!
	os.write_file(deployment, fixture_lock)!
	check(wrong_lock.status == 1 && wrong_lock.stdout == '' && wrong_lock.stderr.contains('local deployment lock differs')
		&& calls(log)! == baseline_calls, 'proposal comparison accepted different lock bytes or reached SSH')!
}

fn qualify_saved_audit(fleet string, work string, approved string, log string, mut env map[string]string) ! {
	config := work + '/inventory.tsv'
	deployment := work + '/lock.json'
	output := work + '/saved-audit'
	args := ['audit-save', config, work + '/receipt', approved, deployment, output, 'first', 'second']
	initial_calls := calls(log)!
	os.write_file(deployment, fixture_lock + ' ')!
	bad_lock := capture(fleet, args, env)!
	check(bad_lock.status == 1 && bad_lock.stderr.contains('local deployment lock differs')
		&& calls(log)! == initial_calls && !os.exists(output), 'a modified local lock reached SSH')!
	os.write_file(deployment, fixture_lock)!
	for index, mode in ['failed-save', 'missing-dependency', 'wrong-dependency'] {
		env['VINIX_FLEET_FIXTURE_MODE'] = mode
		result := capture(fleet, args, env)!
		check(result.status == 1 && result.stdout == '' && !os.exists(output)
			&& calls(log)! == initial_calls + (index + 1) * 2, 'an incomplete audit was saved: ${mode}')!
		if mode != 'failed-save' {
			check(result.stderr.contains('complete locked package set'), 'an incorrect dependency reached the saved audit')!
		}
	}
	env['VINIX_FLEET_FIXTURE_MODE'] = ''
	saved := capture(fleet, args, env)!
	path := output + '/audit.tsv'
	text := os.read_file(path)!
	digest := sha256.hexhash(text)
	after_save := calls(log)!
	check(saved.status == 3 && saved.stdout.contains('Audit SHA-256 ${digest}')
		&& os.stat(output)!.mode & 0o777 == 0o700 && after_save == initial_calls + 8, 'drift was not saved with its digest')!
	check(capture(fleet, args, env)!.status == 1 && os.read_file(path)! == text,
		'saved audit was overwritten')!
	inspect := ['inspect-audit', output, deployment, digest]
	seen := capture(fleet, inspect, env)!
	check(seen.status == 3 && seen.stdout.contains('Audit SHA-256 ${digest}')
		&& seen.stdout.contains('Approved fleet receipt SHA-256 ${approved}')
		&& seen.stdout.contains('first match') && seen.stdout.contains('second drift')
		&& seen.stdout.contains('"id":"runtime"') && calls(log)! == after_save,
		'offline inspection lost the saved audit: ${seen.stdout}${seen.stderr}')!
	mut rows := text.trim_right('\n').split('\n')
	fields := rows.last().split('\t')
	rows[rows.len - 1] = fields[..6].join('\t') + '\t' + base64.encode_str(json2.encode(audit_reply(
		sha256.hexhash(fixture_lock), true, 'missing-dependency')))
	os.write_file(path, rows.join('\n') + '\n')!
	check(capture(fleet, inspect, env)!.stderr.contains('audit differs from the approved SHA-256'),
		'the saved SHA-256 did not detect an edited audit')!
	partial := capture(fleet, inspect[..inspect.len - 1], env)!
	check(partial.status == 1 && partial.stdout == '' && partial.stderr.contains('complete locked package set')
		&& calls(log)! == after_save, 'offline inspection accepted missing locked dependencies')!
	os.write_file(path, text)!
}

fn qualify_audit_save_all(fleet string, work string, inventory string, log string, mut env map[string]string) ! {
	config := work + '/inventory.tsv'
	deployment := work + '/lock.json'
	receipt := work + '/all-audit-review'
	output := work + '/saved-audit-all'
	check(capture(fleet, ['review', config, deployment, receipt, 'second', 'first'], env)!.status == 0,
		'could not review both coverage targets in reverse order')!
	approved := sha256.hexhash(os.read_file(receipt + '/review.tsv')!)
	args := ['audit-save-all', config, receipt, approved, deployment, output]
	initial := calls(log)!
	check(capture(fleet, [...args, 'first'], env)!.status == 1, 'full coverage accepted an alias override')!
	check(capture(fleet, ['audit-save', ...args[1..]], env)!.status == 1,
		'explicit coverage accepted an empty alias list')!
	lines := inventory.split_into_lines()
	for changed in [inventory.replace(public_key(`b`), public_key(`c`)), lines[0] + '\n'] {
		os.write_file(config, changed)!
		refused := capture(fleet, args, env)!
		check(refused.status == 1 && refused.stdout == '' && refused.stderr.contains('second')
			&& calls(log)! == initial && !os.exists(output), 'a changed or missing later host reached SSH')!
	}
	os.write_file(config, lines[1] + '\n' + lines[0] + '\n' +
		'unreviewed\t127.0.0.3\t2203\talex\t${public_key(`c`)}\t${lock_location}\n')!
	for index, mode in ['failed-save', '', 'all-match'] {
		env['VINIX_FLEET_FIXTURE_MODE'] = mode
		directory := if index == 2 { output + '-matched' } else { output }
		start := calls(log)!
		result := capture(fleet, [...args[..5], directory], env)!
		attempted := os.read_lines(log)![start..]
		check(attempted.len == 2 && attempted[0].contains('HostKeyAlias=vinix-fleet-first')
			&& attempted[1].contains('HostKeyAlias=vinix-fleet-second'), 'full coverage used a different host set or order')!
		if index == 0 {
			check(result.status == 1 && result.stdout == '' && result.stderr.contains('second returned status')
				&& !os.exists(directory), 'a later SSH failure published partial coverage')!
			continue
		}
		status := if index == 1 { 3 } else { 0 }
		text := os.read_file(directory + '/audit.tsv')!
		digest := sha256.hexhash(text)
		check(result.status == status && result.stdout.contains('Captured 2 host audits. Audit SHA-256 ${digest}')
			&& os.stat(directory)!.mode & 0o777 == 0o700, 'full coverage lost the audit status, digest or private mode')!
		seen := capture(fleet, ['inspect-audit', directory, deployment, digest], env)!
		check(seen.status == status && seen.stdout.contains('Approved fleet receipt SHA-256 ${approved}')
			&& seen.stdout.contains('first match') && seen.stdout.contains(if index == 1 { 'second drift' } else { 'second match' })
			&& seen.stdout.count('"id":"runtime"') == 2 && calls(log)! == start + 2,
			'full coverage did not retain all host and dependency rows')!
	}
	os.write_file(config, inventory)!
	env['VINIX_FLEET_FIXTURE_MODE'] = ''
}

fn qualify_audit_all(fleet string, work string, inventory string, log string, mut env map[string]string) ! {
	config := work + '/inventory.tsv'
	receipt := work + '/all-audit-review'
	approved := sha256.hexhash(os.read_file(receipt + '/review.tsv')!)
	deployment := work + '/lock.json'
	args := ['audit-all', config, receipt, approved, deployment]
	initial := calls(log)!
	help := capture(fleet, ['--help'], env)!
	check(help.status == 0 && help.stdout.contains('vinix-fleet audit-all INVENTORY RECEIPT_DIR SHA256 LOCK'),
		'full audit was missing from help')!
	check(capture(fleet, [...args, 'first'], env)!.status == 1, 'full audit accepted an alias override')!
	wrong_pin := capture(fleet, ['audit-all', config, receipt, '0'.repeat(64), deployment], env)!
	check(wrong_pin.status == 1 && wrong_pin.stdout == '' && wrong_pin.stderr.contains('approved SHA-256'),
		'full audit ignored the approved review digest')!
	os.write_file(deployment, fixture_lock + ' ')!
	wrong_lock := capture(fleet, args, env)!
	os.write_file(deployment, fixture_lock)!
	check(wrong_lock.status == 1 && wrong_lock.stdout == '' && wrong_lock.stderr.contains('local deployment lock differs'),
		'full audit accepted a different deployment lock')!
	lines := inventory.split_into_lines()
	for changed in [inventory.replace(public_key(`b`), public_key(`c`)), lines[0] + '\n'] {
		os.write_file(config, changed)!
		refused := capture(fleet, args, env)!
		check(refused.status == 1 && refused.stdout == '' && refused.stderr.contains('second'),
			'full audit accepted a changed or missing reviewed inventory row')!
	}
	check(calls(log)! == initial, 'invalid full audit reached SSH')!
	os.write_file(config, lines[1] + '\n' + lines[0] + '\n' +
		'unreviewed\t127.0.0.3\t2203\talex\t${public_key(`c`)}\t${lock_location}\n')!
	for mode, expected in {
		'all-match': ['match', 'match']
		'': ['match', 'drift']
		'failed-audit': ['unavailable', 'drift']
		'failed-save': ['match', 'unavailable']
		'missing-dependency': ['match', 'unavailable']
		'wrong-dependency': ['match', 'unavailable']
	} {
		env['VINIX_FLEET_FIXTURE_MODE'] = mode
		start := calls(log)!
		result := capture(fleet, args, env)!
		attempted := os.read_lines(log)![start..]
		check(attempted.len == 2 && attempted[0].contains('HostKeyAlias=vinix-fleet-first')
			&& attempted[1].contains('HostKeyAlias=vinix-fleet-second'), 'full audit used a different host set or order')!
		status := if 'unavailable' in expected { 1 } else if 'drift' in expected { 3 } else { 0 }
		report := '{"format":1,"architecture":"aarch64","review_sha256":"${approved}","lock_sha256":"${sha256.hexhash(fixture_lock)}","hosts":[{"host":"first","status":"${expected[0]}"},{"host":"second","status":"${expected[1]}"}]}\n'
		check(result.status == status && result.stdout == report && (result.stderr != '') == (status == 1),
			'full audit returned the wrong report for ${mode}: ${result.status} ${result.stdout}${result.stderr}')!
	}
	os.write_file(config, inventory)!
	env['VINIX_FLEET_FIXTURE_MODE'] = ''
}

fn qualify_apply_all(fleet string, work string, inventory string, log string, mut env map[string]string) ! {
	config := work + '/inventory.tsv'
	receipt := work + '/rollout'
	read := ['review', config, work + '/lock.json', receipt, 'second', 'first']
	check(capture(fleet, read, env)!.status == 0, 'could not review both rollout targets')!
	approved := sha256.hexhash(os.read_file(receipt + '/review.tsv')!)
	args := ['apply-all', config, receipt, approved]
	initial := calls(log)!
	check(capture(fleet, args, env)!.stderr.contains('requires an interactive terminal'),
		'rollout allowed execution without a terminal')!
	check(capture_terminal(fleet, ['apply-all', config, receipt, '0'.repeat(64)], env, work)!.stdout.contains('differs from the approved SHA-256'),
		'rollout accepted an incorrect review digest')!
	check(capture_terminal(fleet, [...args, 'first'], env, work)!.stdout.contains('Usage'),
		'rollout allowed a host override')!
	for changed in [inventory.replace(public_key(`b`), public_key(`c`)),
		inventory.split_into_lines()[0] + '\n'] {
		os.write_file(config, changed)!
		check(capture_terminal(fleet, args, env, work)!.status == 1,
			'rollout accepted a changed or absent later host')!
	}
	check(calls(log)! == initial, 'invalid rollout reached SSH')!
	lines := inventory.split_into_lines()
	os.write_file(config, lines[1] + '\n' + lines[0] + '\n' +
		'unreviewed\t127.0.0.3\t2203\talex\t${public_key(`c`)}\t${lock_location}\n')!
	for index, mode in ['failed-first', 'failed-second', 'success'] {
		env['VINIX_FLEET_FIXTURE_MODE'] = mode
		start := calls(log)!
		result := capture_terminal(fleet, args, env, work)!
		os.write_file(work + '/rollout-${mode}.log', 'exit ${result.status}\n${result.stdout}')!
		report := result.stdout.replace('\r', '').all_after('Fleet apply summary\n').trim_space()
		expected := ['first unconfirmed\nsecond skipped', 'first confirmed\nsecond unconfirmed',
			'first confirmed\nsecond confirmed'][index]
		status := if mode == 'success' { 0 } else { 1 }
		check(result.status == status && report == expected
			&& result.stdout.contains('Applying approved fleet receipt SHA-256 ${approved}'),
			'rollout lost a host outcome: ${result.stdout}')!
		attempted := os.read_lines(log)![start..]
		check(attempted.len == if index == 0 { 1 } else { 2 }, 'rollout retried, skipped or added a target')!
		for i, call in attempted {
			alias := ['first', 'second'][i]
			check(call.contains('HostKeyAlias=vinix-fleet-${alias}'), 'rollout applied outside alias order')!
		}
	}
	os.write_file(config, inventory)!
	env['VINIX_FLEET_FIXTURE_MODE'] = ''
}

fn qualify(fleet string, work string) ! {
	os.mkdir(work, mode: 0o700)!
	bin := work + '/bin'
	os.mkdir(bin, mode: 0o700)!
	os.cp(os.executable(), bin + '/ssh')!
	os.chmod(bin + '/ssh', 0o700)!
	config := work + '/inventory.tsv'
	deployment := work + '/lock.json'
	receipt := work + '/receipt'
	log := work + '/calls.log'
	inventory := 'first\t127.0.0.1\t2201\talex\t${public_key(`a`)}\t${lock_location}\n' +
		'second\t127.0.0.2\t2202\talex\t${public_key(`b`)}\t${lock_location}\n'
	os.write_file(config, inventory)!
	os.write_file(deployment, fixture_lock)!
	mut env := os.environ()
	// Exercise quoting of a spaces-containing temporary directory with the real
	// client offline. Fleet commands thereafter can only resolve the fake ssh.
	ssh := os.find_abs_path_of_executable('ssh')!
	env['PATH'] = bin
	env['VINIX_FLEET_FIXTURE_LOG'] = log
	env['VINIX_FLEET_FIXTURE_MODE'] = ''
	env['TMPDIR'] = work + '/temporary space'
	os.mkdir(env['TMPDIR'], mode: 0o700)!
	read := ['review', config, deployment, receipt, 'first', 'second']
	for invalid in [
		inventory.replace('/home/alex/approved.json', '/tmp/evil;command'),
		inventory.replace(public_key(`b`), public_key(`a`)),
		inventory.replace('2201', '02201'),
	] {
		os.write_file(config, invalid)!
		check(capture(fleet, read, env)!.status != 0 && calls(log)! == 0, 'invalid inventory reached SSH')!
	}
	os.write_file(config, inventory)!
	check(capture(fleet, [...read, 'first'], env)!.status != 0 && calls(log)! == 0, 'duplicate target reached SSH')!
	env['VINIX_FLEET_FIXTURE_MODE'] = 'refuse-review'
	check(capture(fleet, read, env)!.status != 0 && !os.exists(receipt) && calls(log)! == 2, 'partial fleet review published')!
	env['VINIX_FLEET_FIXTURE_MODE'] = 'wrong-review'
	check(capture(fleet, read, env)!.status != 0 && !os.exists(receipt) && calls(log)! == 3, 'wrong review mode published')!
	env['VINIX_FLEET_FIXTURE_MODE'] = ''
	result := capture(fleet, read, env)!
	check(result.status == 0 && calls(log)! == 5, 'complete review failed: ${result.stderr}')!
	receipt_path := receipt + '/review.tsv'
	approved := os.read_file(receipt_path)!
	digest := sha256.hexhash(approved)
	inspect := capture(fleet, ['inspect', receipt], env)!
	check(inspect.status == 0 && inspect.stdout.contains('Receipt SHA-256 ${digest}')
		&& inspect.stdout.contains('Editor workbench') && inspect.stdout.contains('b'.repeat(64))
		&& calls(log)! == 5 && os.stat(receipt)!.mode & 0o777 == 0o700,
		'incomplete inspection or nonprivate receipt')!
	// OpenSSH's configuration printer does not connect to the fixture address.
	exact := json2.decode[[]string](os.read_lines(log)![3])!
	configuration := sourcecommand.capture([ssh, '-G', ...exact[..exact.index('--')], '127.0.0.1'],
		os.environ(), 10, 64 * 1024, unsafe { nil })!
	check(configuration.status == 0 && configuration.stdout.contains('hostkeyalias vinix-fleet-first')
		&& configuration.stdout.contains('temporary space') && configuration.stdout.contains('stricthostkeychecking true'),
		'OpenSSH refused the generated pin configuration: ${configuration.stderr}')!
	apply := ['apply', config, receipt, digest, 'first']
	check(capture(fleet, apply, env)!.status != 0 && calls(log)! == 5, 'apply without terminal reached SSH')!
	check(capture_terminal(fleet, ['apply', config, receipt, '1'.repeat(64), 'first'], env, work)!.status != 0
		&& calls(log)! == 5, 'apply with changed receipt approval reached SSH')!
	os.write_file(receipt_path, approved.replace(sha256.hexhash(fixture_lock), 'e'.repeat(64)))!
	check(capture_terminal(fleet, apply, env, work)!.status != 0 && calls(log)! == 5,
		'a modified receipt reached SSH under its previous approval')!
	os.write_file(receipt_path, approved)!
	check(capture_terminal(fleet, ['apply', config, receipt, digest, 'unreviewed'], env, work)!.status != 0
		&& calls(log)! == 5, 'an unreviewed target reached SSH')!
	os.write_file(config, inventory.replace(public_key(`a`), public_key(`c`)))!
	check(capture_terminal(fleet, apply, env, work)!.status != 0 && calls(log)! == 5, 'changed inventory reached SSH')!
	os.write_file(config, inventory)!
	ok := capture_terminal(fleet, apply, env, work)!
	check(ok.status == 0 && calls(log)! == 6 && ok.stdout.contains('first apply confirmed'), 'approved apply failed: ${ok.stdout}')!
	env['VINIX_FLEET_FIXTURE_MODE'] = 'failed-apply'
	lost := capture_terminal(fleet, ['apply', config, receipt, digest, 'second'], env, work)!
	check(lost.status != 0 && calls(log)! == 7 && lost.stdout.contains('Audit the host before retrying'),
		'ambiguous apply was retried or reported complete')!
	env['VINIX_FLEET_FIXTURE_MODE'] = ''
	audit := ['audit', config, receipt, digest, 'first', 'second']
	coverage := capture(fleet, audit, env)!
	check(coverage.status == 3 && calls(log)! == 9 && coverage.stdout.contains('first match')
		&& coverage.stdout.contains('second drift'), 'per-host audit did not distinguish drift')!
	env['VINIX_FLEET_FIXTURE_MODE'] = 'failed-audit'
	partial := capture(fleet, audit, env)!
	check(partial.status == 1 && calls(log)! == 11 && partial.stdout.contains('second drift'),
		'an unavailable host prevented the other coverage result')!
	env['VINIX_FLEET_FIXTURE_MODE'] = 'wrong-audit'
	check(capture(fleet, audit, env)!.status == 1 && calls(log)! == 13,
		'audit accepted a different lock digest')!
	qualify_saved_audit(fleet, work, digest, log, mut env)!
	qualify_audit_comparison(fleet, work, digest, log, env)!
	qualify_audit_save_all(fleet, work, inventory, log, mut env)!
	qualify_audit_all(fleet, work, inventory, log, mut env)!
	qualify_apply_all(fleet, work, inventory, log, mut env)!
	qualify_review_comparison(fleet, work, log, env)!
	println('FLEET PASS review, inspect, terminal apply, route pinning, retry audit, saved coverage, full reviewed coverage, JSON audit, pinned offline comparison, ordered rollout and proposal comparison')
}

fn main() {
	if os.file_name(os.args[0]) == 'ssh' {
		exit(fake_ssh(os.args[1..]) or {
			eprintln(err)
			1
		})
	}
	if os.args.len != 3 {
		eprintln('usage: fleet-fixture FLEET_BINARY NEW_STATE_DIR')
		exit(2)
	}
	qualify(os.real_path(os.args[1]), os.abs_path(os.args[2])) or {
		eprintln(err)
		exit(1)
	}
}
