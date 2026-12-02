// SPDX-License-Identifier: GPL-2.0-or-later
module main

import crypto.sha256
import hwhost
import os
import time
import tools.packages.pkgprotocol
import tools.sourcecommand

const lock_path = '/home/fleet-admin/approved.json'
const wrong_password = 'deliberately incorrect fixture input'

fn (target &Target) inventory(key string) string {
	return '${target.name}\t127.0.0.1\t${target.port}\tfleet-admin\t${key}\t${lock_path}\n'
}

fn (target &Target) pinned_options(work string) []string {
	return ['-F', '/dev/null', '-o', 'BatchMode=yes', '-o', 'StrictHostKeyChecking=yes', '-o',
		'HostKeyAlgorithms=ssh-ed25519', '-o', 'HostKeyAlias=fixture-${target.name}', '-o',
		'UserKnownHostsFile="${work}/known_hosts"', '-o', 'GlobalKnownHostsFile=none', '-o',
		'IdentityFile=none', '-o', 'ConnectTimeout=3', '-o', 'Port=${target.port}']
}

fn (target &Target) remote(work string, command []string, env map[string]string) !string {
	return checked(['ssh', ...target.pinned_options(work), '-nT', 'fleet-admin@127.0.0.1', ...command], env)
}

fn (target &Target) require_login(work string, env map[string]string) ! {
	argv := ['ssh', ...target.pinned_options(work), '-nT', 'fleet-admin@127.0.0.1', '/bin/busybox',
		'id', '-u']
	deadline := time.sys_mono_now() + 65 * time.second
	for time.sys_mono_now() < deadline && !hwhost.interrupted() {
		result := sourcecommand.capture(argv, env, 5, 4096, hwhost.interrupted)!
		if result.status == 0 && result.stdout.trim_space().u32() >= 1000 { return }
		if !result.stderr.contains('Connection refused') && !result.stderr.contains('Connection reset')
			&& !result.stderr.contains('Connection closed') && !result.stderr.contains('timed out') {
			return error('${target.name} did not authenticate as an ordinary SSH account: ${result.stderr}')
		}
		time.sleep(200 * time.millisecond)
	}
	return error('${target.name} did not accept connections through its SSH forward')
}

fn (target &Target) stage_lock(work string, env map[string]string, file string) ! {
	if file.contains_any('\n\r"\\') { return error('fixture state path cannot be quoted for SFTP') }
	batch := work + '/sftp.batch'
	os.write_file(batch, 'put "${file}" ${lock_path}\n')!
	checked(['sftp', ...target.pinned_options(work), '-b', batch, 'fleet-admin@127.0.0.1'], env)!
}

struct Fixture {
	fleet       string
	work        string
	environment map[string]string
}

fn (fixture &Fixture) record(label string, result sourcecommand.Output) ! {
	mut log := os.open_append(fixture.work + '/operations.log')!
	defer { log.close() }
	log.writeln('${label}: exit ${result.status}\n${result.stdout}${result.stderr}')!
}

fn (fixture &Fixture) command(label string, arguments []string) !sourcecommand.Output {
	result := sourcecommand.capture([fixture.fleet, ...arguments], fixture.environment, 45,
		128 * 1024, hwhost.interrupted)!
	fixture.record(label, result)!
	return result
}

fn (fixture &Fixture) apply(argv []string, passwords []string) !sourcecommand.Output {
	mut child := sourcecommand.spawn_pty([fixture.fleet, ...argv], fixture.environment, fixture.work)!
	defer { child.close() or {} }
	mut output := ''
	mut sent := 0
	mut buffer := []u8{len: 512}
	deadline := time.sys_mono_now() + 45 * time.second
	for time.sys_mono_now() < deadline && !hwhost.interrupted() {
		count := child.read(mut buffer, 100)!
		if count == 0 {
			if !child.settle(2)! || sent != passwords.len {
				return error('package apply did not finish its PTY prompt: ${output}')
			}
			result := sourcecommand.Output{ status: child.poll()!.return_code, stdout: output }
			fixture.record('${argv[0]} ${argv.last()}', result)!
			return result
		}
		if count > 0 { output += buffer[..count].bytestr() }
		if output.len > 64 * 1024 { return error('package apply produced excessive output') }
		if output.count('Your administrator password: ') > sent {
			if sent >= passwords.len { return error('package apply prompted for an unexpected password') }
			child.write((passwords[sent] + '\n').bytes())!
			sent++
		}
		if passwords.any(output.contains(it)) { return error('package apply exposed the fixture password') }
	}
	return error('package apply timed out: ${output}')
}

fn require_status(result sourcecommand.Output, status int, markers []string) ! {
	if result.status != status || markers.any(!result.stdout.contains(it) && !result.stderr.contains(it)) {
		return error('wanted status ${status}, markers ${markers}, got ${result.status}: ${result.stdout}${result.stderr}')
	}
}

fn (fixture &Fixture) audit(audit []string, digest string, matches []bool) ! {
	result := fixture.command('audit', audit)!
	check_audit_rows(result, result.stdout.split_into_lines(), digest, matches)!
}

fn check_audit_rows(result sourcecommand.Output, lines []string, digest string, matches []bool) ! {
	status := if matches.all(it) { 0 } else { 3 }
	if result.status != status || lines.len != matches.len {
		return error('incorrect fleet audit result: ${result.status} ${result.stdout}${result.stderr}')
	}
	for index, line in lines {
		name := ['first', 'second'][index]
		matched := matches[index]
		prefix := '${name} ${if matched { 'match' } else { 'drift' }} '
		if !line.starts_with(prefix) { return error('missing audit for ${name}: ${line}') }
		mut report := pkgprotocol.decode_deployment_audit(line[prefix.len..])!
		defer { report.close() }
		if report.matches != matched || report.deployment_sha256 != digest
			|| report.rows.map(it.id) != ['fleet-common', 'fleet-editor']
			|| report.rows.any(it.expected_version != '1.0.0'
			|| it.status != (if matched { 'match' } else { 'missing' })) {
			return error('incorrect audit details for ${name}: ${line}')
		}
	}
}

fn (fixture &Fixture) saved_audit(arguments []string, label string, lock_digest string, matches []bool) ! {
	output := fixture.work + '/audit-' + label
	result := fixture.command('save ${label} coverage', ['audit-save-all', ...arguments, output])!
	data := os.read_file(output + '/audit.tsv')!
	digest := sha256.hexhash(data)
	status := if matches.all(it) { 0 } else { 3 }
	require_status(result, status, ['Captured 2 host audits.', 'Audit SHA-256 ${digest}'])!
	inspected := fixture.command('inspect ${label} coverage', ['inspect-audit', output, arguments[3], digest])!
	require_status(inspected, status, ['Approved fleet receipt SHA-256 ${arguments[2]}'])!
	lines := inspected.stdout.split_into_lines().filter(it.starts_with('first match {')
		|| it.starts_with('first drift {') || it.starts_with('second match {') || it.starts_with('second drift {'))
	check_audit_rows(inspected, lines, lock_digest, matches)!
}

fn (fixture &Fixture) audit_all(arguments []string, architecture string, lock_digest string, expected []string) ! {
	result := fixture.command('audit-all ${expected.join(" ")}', ['audit-all', ...arguments])!
	status := if 'unavailable' in expected { 1 } else if 'drift' in expected { 3 } else { 0 }
	report := '{"format":1,"architecture":"${architecture}","review_sha256":"${arguments[2]}","lock_sha256":"${lock_digest}","hosts":[{"host":"first","status":"${expected[0]}"},{"host":"second","status":"${expected[1]}"}]}\n'
	if result.status != status || result.stdout != report || (result.stderr != '') != (status == 1) {
		return error('incorrect full audit status: ${result.status} ${result.stdout}${result.stderr}')
	}
}

fn (fixture &Fixture) deploy(first &Target, second &Target) ! {
	work := fixture.work
	env := fixture.environment
	for target in [first, second] {
		target.require_login(work, env)!
	}
	deployment_path := work + '/lock.json'
	bytes := first.remote(work, ['/usr/bin/vinix-package', 'deployment-lock', 'fleet-editor'], env)!
	mut document := pkgprotocol.decode_deployment_document(bytes)!
	defer { document.close() }
	if document.format != 2 || document.packages != ['fleet-editor']
		|| document.locked.map(it.id) != ['fleet-common', 'fleet-editor'] {
		return error('invalid deployment lock produced by guest package CLI')
	}
	os.write_file(deployment_path, bytes)!
	for target in [first, second] {
		target.stage_lock(work, env, deployment_path)!
	}
	lock_digest := sha256.hexhash(bytes)
	inventory := work + '/inventory.tsv'
	receipt := work + '/receipt'
	review := ['review', inventory, deployment_path, receipt, second.name, first.name]
	os.write_file(inventory, second.inventory(first.key) + first.inventory(second.key))!
	wrong_key := fixture.command('review with swapped host pins', review)!
	if wrong_key.status != 1 || os.exists(receipt) || !wrong_key.stderr.contains('second returned status 255')
		|| !wrong_key.stderr.contains('REMOTE HOST IDENTIFICATION HAS CHANGED') {
		return error('review did not refuse the wrong Ed25519 host pin: ${wrong_key.stderr}')
	}
	os.write_file(inventory, second.inventory(second.key) + first.inventory(first.key))!
	require_status(fixture.command('review two guests', review)!, 0, ['Captured 2 host reviews.'])!
	digest := sha256.hexhash(os.read_file(receipt + '/review.tsv')!)
	inspected := fixture.command('inspect receipt', ['inspect', receipt])!
	require_status(inspected, 0, ['Receipt SHA-256 ${digest}',
		'Deployment lock SHA-256 ${lock_digest}', 'Pinned host key ssh-ed25519 ${first.key}',
		'Pinned host key ssh-ed25519 ${second.key}'])!
	proposals := inspected.stdout.split_into_lines().filter(it.starts_with('{'))
	if proposals.len != 2 { return error('review is missing a package proposal') }
	for proposal in proposals {
		mut item := pkgprotocol.decode_review(proposal)!
		defer { item.close() }
		if item.operation != 'deploy-add' || !item.rows.any(it.id == 'fleet-editor' && it.action == 'install')
			|| item.rows.any(it.action == 'remove') {
			return error('incorrect additions proposal: ${proposal}')
		}
	}
	audit := ['audit', inventory, receipt, digest, first.name, second.name]
	saved_audit := [inventory, receipt, digest, deployment_path]
	apply_first := ['apply', inventory, receipt, digest, first.name]
	rollout := ['apply-all', inventory, receipt, digest]
	fixture.audit(audit, lock_digest, [false, false])!
	fixture.audit_all(saved_audit, document.architecture, lock_digest, ['drift', 'drift'])!
	fixture.saved_audit(saved_audit, 'before', lock_digest, [false, false])!
	require_status(fixture.apply(rollout, [wrong_password])!, 1, ['password was rejected',
		'first unconfirmed', 'second skipped'])!
	fixture.audit(audit, lock_digest, [false, false])!
	changed := work + '/changed-lock.json'
	os.write_file(changed, bytes + ' ')!
	second.stage_lock(work, env, changed)!
	fixture.audit_all(saved_audit, document.architecture, lock_digest, ['drift', 'unavailable'])!
	partial := work + '/audit-partial'
	require_status(fixture.command('refuse partial coverage', ['audit-save-all', ...saved_audit, partial])!,
		1, ['second returned status', 'SHA-256 differs'])!
	if os.exists(partial) { return error('second host failure published a partial audit') }
	second.stage_lock(work, env, deployment_path)!
	first.stage_lock(work, env, changed)!
	require_status(fixture.apply(apply_first, [test_password])!, 1, ['SHA-256 differs'])!
	first.stage_lock(work, env, deployment_path)!
	fixture.audit(audit, lock_digest, [false, false])!
	second.stage_lock(work, env, changed)!
	require_status(fixture.apply(rollout, [test_password, test_password])!, 1, ['first confirmed',
		'second unconfirmed', 'SHA-256 differs'])!
	second.stage_lock(work, env, deployment_path)!
	fixture.audit(audit, lock_digest, [true, false])!
	fixture.audit_all(saved_audit, document.architecture, lock_digest, ['match', 'drift'])!
	fixture.saved_audit(saved_audit, 'first', lock_digest, [true, false])!
	retry := work + '/retry-receipt'
	require_status(fixture.command('review after interrupted rollout', ['review', inventory,
		deployment_path, retry, second.name, first.name])!, 0, ['Captured 2 host reviews.'])!
	retry_digest := sha256.hexhash(os.read_file(retry + '/review.tsv')!)
	require_status(fixture.apply(['apply-all', inventory, retry, retry_digest],
		[test_password, test_password])!, 0, ['first confirmed', 'second confirmed'])!
	fixture.audit(audit, lock_digest, [true, true])!
	fixture.audit_all(saved_audit, document.architecture, lock_digest, ['match', 'match'])!
	fixture.saved_audit(saved_audit, 'after', lock_digest, [true, true])!
}

fn run() ! {
	if os.args.len !in [8, 11] || os.args[1] !in ['aarch64', 'x86_64']! {
		return error('usage: fleet-guest ARCH KERNEL PACKAGED_NETWORK_ROOT FLEET_BINARY NEW_STATE_DIR PORT1 PORT2 [DIRECTORY_BINARY LDAP_PORT LDAP_TRUST_PEM]')
	}
	directory := os.args.len == 11
	hwhost.watch_interrupts()
	host := hwhost.find_host(hwhost.find_root(@FILE)!, os.args[1], '')!
	kernel, input, fleet, work := os.abs_path(os.args[2]), os.abs_path(os.args[3]), os.abs_path(os.args[4]), os.abs_path(os.args[5])
	first_port, second_port := os.args[6].int(), os.args[7].int()
	if !os.is_file(kernel) || !os.is_executable(fleet) || first_port < 1024 || first_port > 65535
		|| second_port < 1024 || second_port > 65535 || first_port == second_port {
		return error('provide a kernel, an executable fleet CLI and two distinct unprivileged TCP ports')
	}
	os.mkdir(work, mode: 0o700)!
	client := work + '/client'
	checked(['ssh-keygen', '-q', '-t', 'ed25519', '-N', '', '-f', client], {})!
	defer { os.rm(client) or {} }
	stage, guest := stage_guest(host, input, work, client + '.pub', directory)!
	socket := work + '/agent.sock'
	mut agent := hwhost.start_child(['ssh-agent', '-D', '-a', socket], {}, work + '/agent.log')!
	defer { agent.stop() }
	for _ in 0 .. 30 {
		if os.exists(socket) || agent.poll() { break }
		time.sleep(100 * time.millisecond)
	}
	mut env := os.environ()
	env['SSH_AUTH_SOCK'] = socket
	checked(['ssh-add', client], env)!
	os.rm(client)!
	mut first := start_target(host, 'first', first_port, work + '/first', kernel, stage, guest)!
	defer { first.child.stop() }
	mut second := start_target(host, 'second', second_port, work + '/second', kernel, stage, guest)!
	defer { second.child.stop() }
	if first.key == second.key { return error('both guests presented the same SSH host key') }
	os.write_file(work + '/known_hosts', 'fixture-first ssh-ed25519 ${first.key}\nfixture-second ssh-ed25519 ${second.key}\n')!
	fixture := Fixture{ fleet: fleet, work: work, environment: env }
	fixture.deploy(&first, &second)!
	if directory {
		fixture.review_directory(&first, &second, os.abs_path(os.args[8]), os.args[9], os.abs_path(os.args[10]))!
	}
	for target in [&first, &second] {
		target.remote(work, ['/bin/busybox', 'touch', '/home/fleet-admin/finish'], env)!
	}
	first.wait_serial('HWTEST PASS fleet-packaged-ssh', 20)!
	second.wait_serial('HWTEST PASS fleet-packaged-ssh', 20)!
	println('FLEET QEMU PASS two pinned OpenSSH hosts, SFTP, reviewed PTY rollout, stop on failure, audit and package integrity')
}

fn main() {
	run() or {
		eprintln(err)
		exit(1)
	}
}
