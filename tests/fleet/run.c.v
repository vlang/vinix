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

const fixture_lock = '{"format":2,"architecture":"aarch64","packages":["editor"],"locked":[{"id":"editor","version":"1.2.3","architecture":"aarch64","repository":"organization","public_key":"' + 'c'.repeat(64) + '","minimum_sequence":1,"metadata_sha256":"' + 'd'.repeat(64) + '"}]}\n'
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

fn audit_reply(digest string, drift bool) pkgprotocol.DeploymentAudit {
	return pkgprotocol.DeploymentAudit{
		format:            1
		generation:        3
		architecture:      'aarch64'
		deployment_sha256: digest
		matches:           !drift
		rows:              [pkgprotocol.DeploymentAuditRow{
			id:                'editor'
			status:            if drift { 'missing' } else { 'match' }
			expected_version:  '1.2.3'
			installed_version: if drift { '' } else { '1.2.3' }
		}]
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
			drift := name == 'second'
			println(json2.encode(audit_reply(if mode == 'wrong-audit' {
				'e'.repeat(64)
			} else {
				digest
			}, drift)))
			return if drift { 3 } else { 0 }
		}
	}
	if command == ['admin', 'deployment-add-apply', review_reply(name).fingerprint, lock_location,
		digest] {
		check(options.contains('-t') && !options.contains('-n') && C.isatty(0) == 1 && C.isatty(1) == 1,
			'administrator action did not inherit its terminal')!
		return if mode == 'failed-apply' { 255 } else { 0 }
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
	println('FLEET PASS review, inspect, terminal apply, route pinning and retry audit')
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
