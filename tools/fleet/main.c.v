// SPDX-License-Identifier: GPL-2.0-or-later
module main

import crypto.sha256
import os
import tools.packages.pkgcore
import tools.packages.pkgprotocol
import tools.sourcecommand
import x.json2

#include <unistd.h>

fn C.isatty(int) int

const remote_tool = '/usr/bin/vinix-package'
const ssh_report_limit = 512 * 1024
const receipt_limit = 8 * 1024 * 1024
const usage = 'Usage\n  vinix-fleet review INVENTORY LOCK NEW_RECEIPT_DIR HOST [HOST ...]\n  vinix-fleet inspect RECEIPT_DIR\n  vinix-fleet audit INVENTORY RECEIPT_DIR SHA256 HOST [HOST ...]\n  vinix-fleet apply INVENTORY RECEIPT_DIR SHA256 HOST\n'

fn ssh_arguments(ssh string, pins string, host Host, terminal bool, command []string) []string {
	mut args := [ssh, '-F', '/dev/null', '-S', 'none', '-p', host.port.str(), '-l', host.user,
		'-o', 'BatchMode=yes', '-o', 'StrictHostKeyChecking=yes', '-o', 'HostKeyAlgorithms=ssh-ed25519',
		'-o', 'HostKeyAlias=${host.alias()}', '-o', 'UserKnownHostsFile="${pins}"', '-o',
		'GlobalKnownHostsFile=none', '-o', 'CheckHostIP=no', '-o', 'UpdateHostKeys=no', '-o',
		'ClearAllForwardings=yes', '-o', 'ForwardAgent=no', '-o', 'ForwardX11=no', '-o',
		'ConnectTimeout=8', '-o', 'ServerAliveInterval=15', '-o', 'ServerAliveCountMax=2']
	args << if terminal { ['-t'] } else { ['-T', '-n'] }
	args << ['--', host.address, remote_tool]
	args << command
	return args
}

fn ssh_pins(work string, hosts []Host) !string {
	path := os.abs_path(os.join_path(work, 'known_hosts'))
	// OpenSSH expands percent and environment tokens even in quoted settings.
	if path.bytes().any(it < 32 || it == 127 || it in [u8(`%`), `$`, `"`, `\\`]) {
		return error('temporary directory path is incompatible with OpenSSH host pinning')
	}
	os.write_file(path, hosts.map('${it.alias()} ssh-ed25519 ${it.key}\n').join(''))!
	return path
}

fn read_ssh(args []string) !sourcecommand.Output {
	return sourcecommand.capture(args, os.environ(), 120, ssh_report_limit, unsafe { nil })
}

fn failed_ssh(host Host, result sourcecommand.Output) IError {
	mut detail := []u8{cap: 512}
	for byte in result.stderr {
		if detail.len == 512 { break }
		detail << if byte >= 32 && byte <= 126 { byte } else { u8(` `) }
	}
	return error('${host.name} returned status ${result.status}: ${detail.bytestr().trim_space()}')
}

fn review_fleet(args []string) ! {
	hosts := select_hosts(read_inventory(args[0])!, args[3..])!
	lock_body := pkgcore.read_metadata(args[1])!
	mut document := pkgprotocol.decode_deployment_document(lock_body)!
	defer { document.close() }
	if document.format != 2 || document.packages.len == 0 || document.locked.len == 0
		|| document.architecture !in ['aarch64', 'x86_64']! {
		return error('review requires a nonempty format-2 deployment lock for one architecture')
	}
	if os.exists(args[2]) || os.is_link(args[2]) { return error('choose a new receipt directory') }
	digest := sha256.hexhash(lock_body)
	mut names := document.packages.clone()
	names.sort()
	validate_names(names)!
	ssh := os.find_abs_path_of_executable('ssh')!
	work := sourcecommand.temporary('vinix-fleet')!
	defer { os.rmdir_all(work) or {} }
	pins := ssh_pins(work, hosts)!
	mut entries := []Entry{cap: hosts.len}
	for host in hosts {
		result := read_ssh(ssh_arguments(ssh, pins, host, false, ['--json', 'deployment-add-review',
			host.lock_path, digest])) or { return error('${host.name} review failed: ${err}') }
		if result.status != 0 { return failed_ssh(host, result) }
		mut review := checked_review(host, result.stdout.trim_space(), document.architecture, names)!
		report := json2.encode(review)
		review.close()
		if report.len > ssh_report_limit {
			return error('${host.name} review exceeds the fleet report limit')
		}
		entries << Entry{ host: host, report: report }
	}
	text := receipt_text(Receipt{
		architecture: document.architecture
		lock_sha256:  digest
		names:        names
		entries:      entries
	})!
	write_receipt(args[2], text)!
	println('Captured ${entries.len} host reviews. Receipt SHA-256 ${sha256.hexhash(text)}')
}

fn audit_fleet(ssh string, pins string, receipt Receipt, hosts []Host) int {
	mut code := 0
	for host in hosts {
		result := read_ssh(ssh_arguments(ssh, pins, host, false, ['--json', 'deployment-add-audit',
			host.lock_path, receipt.lock_sha256])) or {
			eprintln('${host.name} audit unavailable: ${err}')
			code = 1
			continue
		}
		if result.status !in [0, 3]! {
			eprintln(failed_ssh(host, result))
			code = 1
			continue
		}
		mut report := pkgprotocol.decode_deployment_audit(result.stdout) or {
			eprintln('${host.name} returned an invalid audit: ${err}')
			code = 1
			continue
		}
		defer { report.close() }
		if report.deployment_sha256 != receipt.lock_sha256 || report.architecture != receipt.architecture
			|| report.matches != (result.status == 0) || !audit_covers_roots(report.rows, receipt.names) {
			eprintln('${host.name} returned an audit for different inputs')
			code = 1
			continue
		}
		println('${host.name} ${if report.matches { 'match' } else { 'drift' }} ${json2.encode(report)}')
		if !report.matches && code == 0 { code = 3 }
	}
	return code
}

fn apply_host(ssh string, pins string, receipt Receipt, host Host) ! {
	entry := receipt.entries.filter(it.host.name == host.name)[0]
	mut review := pkgprotocol.decode_review(entry.report)!
	defer { review.close() }
	println('Applying the reviewed additions on ${host.name} (${host.user}@${host.address}:${host.port})')
	flush_stdout()
	argv := ssh_arguments(ssh, pins, host, true, ['admin', 'deployment-add-apply', review.fingerprint,
		host.lock_path, receipt.lock_sha256])
	// Inherit the current terminal and foreground process group. The remote
	// package client owns the administrator password prompt and its receipt.
	mut child := os.new_process(argv[0])
	defer { child.close() }
	child.set_args(argv[1..])
	child.wait()
	if child.pid <= 0 || child.code != 0 {
		return error('${host.name} apply was not confirmed (SSH status ${child.code}). Audit the host before retrying.')
	}
	println('${host.name} apply confirmed')
}

fn read_operation(operation string, args []string) !int {
	if !pkgcore.digest_valid(args[2]) {
		return error('supply the complete receipt SHA-256 from inspect')
	}
	receipt, digest := load_receipt(args[1])!
	if digest != args[2] { return error('the receipt differs from the approved SHA-256') }
	hosts := select_hosts(receipt.entries.map(it.host), args[3..])!
	current := select_hosts(read_inventory(args[0])!, args[3..])!
	for index, host in hosts {
		if host != current[index] {
			return error('${host.name} differs from the reviewed inventory entry')
		}
	}
	if operation == 'apply' && (C.isatty(0) != 1 || C.isatty(1) != 1) {
		return error('apply requires an interactive terminal for Vinix administrator approval')
	}
	ssh := os.find_abs_path_of_executable('ssh')!
	work := sourcecommand.temporary('vinix-fleet')!
	defer { os.rmdir_all(work) or {} }
	pins := ssh_pins(work, hosts)!
	if operation == 'audit' { return audit_fleet(ssh, pins, receipt, hosts) }
	apply_host(ssh, pins, receipt, hosts[0])!
	return 0
}

fn run(args []string) !int {
	if args.len == 0 || args == ['help'] || args == ['--help'] {
		print(usage)
		return 0
	}
	match args[0] {
		'review' {
			if args.len < 5 { return error(usage) }
			review_fleet(args[1..])!
		}
		'inspect' {
			if args.len != 2 { return error(usage) }
			receipt, digest := load_receipt(args[1])!
			println('Receipt SHA-256 ${digest}')
			println('Deployment lock SHA-256 ${receipt.lock_sha256}')
			for entry in receipt.entries {
				host := entry.host
				println('\n${host.name} ${host.user}@${host.address}:${host.port} ${host.lock_path}')
				println('Pinned host key ssh-ed25519 ${host.key}')
				println(entry.report)
			}
		}
		'audit', 'apply' {
			if args.len < 5 || (args[0] == 'apply' && args.len != 5) { return error(usage) }
			return read_operation(args[0], args[1..])
		}
		else { return error(usage) }
	}
	return 0
}

fn main() {
	code := run(os.args[1..]) or {
		eprintln('vinix-fleet: ${err}')
		exit(1)
	}
	exit(code)
}
