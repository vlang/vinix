// SPDX-License-Identifier: GPL-2.0-or-later
module main

import accountcore
import crypto.sha256
import encoding.base64
import os
import tools.fleet.fleetcore
import tools.packages.pkgcore
import tools.sourcecommand

const fleet_header = 'vinix-ssh-reconciliation-fleet\t1\t'
const fleet_report_limit = 2 * inventory_reply_limit
const fleet_receipt_limit = fleetcore.batch_limit * ((fleet_report_limit + 2) / 3 * 4 + 512) + 1024

struct FleetEntry {
	host   fleetcore.Host
	report string
}

struct FleetReceipt {
	authority string
	source    accountcore.SshDirectorySource
	entries   []FleetEntry
}

fn (receipt FleetReceipt) encode() string {
	mut lines := [fleet_header + receipt.authority, receipt.source.encode()]
	for entry in receipt.entries {
		lines << entry.host.row() + '\t' + base64.encode_str(entry.report)
	}
	return lines.join('\n') + '\n'
}

fn parse_fleet_receipt(text string) !FleetReceipt {
	if text.len > fleet_receipt_limit || !text.ends_with('\n') {
		return error('invalid SSH directory fleet receipt size or terminator')
	}
	lines := text[..text.len - 1].split_nth('\n', fleetcore.batch_limit + 5)
	if lines.len < 5 || lines.len > fleetcore.batch_limit + 4 || !lines[0].starts_with(fleet_header) {
		return error('invalid SSH directory fleet receipt header or host count')
	}
	authority := lines[0][fleet_header.len..]
	if !accountcore.valid_ssh_authority_fingerprint(authority) { return error('invalid SSH authority pin') }
	source := accountcore.parse_ssh_directory_source(lines[1..4])!
	mut entries := []FleetEntry{cap: lines.len - 4}
	for line in lines[4..] {
		fields := line.split_nth('\t', 8)
		if fields.len != 7 || fields[6].len > (fleet_report_limit + 2) / 3 * 4 {
			return error('invalid SSH directory fleet receipt host row or report size')
		}
		host := fleetcore.parse_host(fields[..6])!
		report := base64.decode_str(fields[6])
		if report.len > fleet_report_limit || base64.encode_str(report) != fields[6] {
			return error('invalid SSH directory fleet report encoding')
		}
		if report != '' {
			reviews := parse_review_batch(report)!
			if reviews.any(it.source != source || it.snapshot.fingerprint != authority) {
				return error('${host.name} review uses different directory or SSH authority settings')
			}
		}
		entries << FleetEntry{host, report}
	}
	fleetcore.validate_hosts(entries.map(it.host))!
	return FleetReceipt{authority, source, entries}
}

fn load_fleet_receipt(directory string) !(FleetReceipt, string) {
	fleetcore.private_directory(directory)!
	text := pkgcore.read_metadata(os.join_path(directory, fleetcore.receipt_file))!
	return parse_fleet_receipt(text)!, sha256.hexhash(text)
}

fn load_approved_fleet_receipt(directory string, approved string) !FleetReceipt {
	if !pkgcore.digest_valid(approved) { return error('supply an approved receipt SHA-256') }
	receipt, digest := load_fleet_receipt(directory)!
	if approved != digest { return error('the fleet directory receipt differs from the approved SHA-256') }
	return receipt
}

fn review_fleet(args []string) ! {
	inventory, target, authority := args[0], args[1], args[2]
	if !accountcore.valid_ssh_authority_fingerprint(authority) { return error('invalid SSH authority pin') }
	hosts := fleetcore.select_hosts(fleetcore.read_inventory(inventory)!, args[7..])!
	directory := directory_settings(args[3..7])!
	if os.exists(target) || os.is_link(target) { return error('choose a new receipt directory') }
	ssh := os.find_abs_path_of_executable('ssh')!
	work := sourcecommand.temporary('vinix-ssh-directory')!
	defer { os.rmdir_all(work) or {} }
	pins := fleetcore.ssh_pins(work, hosts)!
	mut entries := []FleetEntry{cap: hosts.len}
	for host in hosts {
		snapshots := captured_inventory(ssh, pins, host, authority) or { return error('${host.name}: ${err.msg()}') }
		report := if snapshots.len == 0 { '' } else {
			review_batch(directory, snapshots) or { return error('${host.name}: ${err.msg()}') }
		}
		if report.len > fleet_report_limit { return error('${host.name} review exceeds the fleet report limit') }
		entries << FleetEntry{host, report}
	}
	text := FleetReceipt{authority, directory.source, entries}.encode()
	fleetcore.write_receipt(target, text)!
	println('Captured ${entries.len} host inventories. Receipt SHA-256 ${sha256.hexhash(text)}')
}

fn inspect_fleet(directory string) ! {
	receipt, digest := load_fleet_receipt(directory)!
	println('Receipt SHA-256 ${digest}\nSSH authority ${receipt.authority}\n${receipt.source.encode()}')
	for entry in receipt.entries {
		host := entry.host
		println('\n${host.name} ${host.user}@${host.address}:${host.port}')
		println('Pinned host key ssh-ed25519 ${host.key}')
		if entry.report == '' {
			println('No enrollments for this authority')
		} else {
			print(entry.report)
		}
	}
}

fn select_fleet_review(args []string) ! {
	inventory, directory, approved, alias, account := args[0], args[1], args[2], args[3], args[4]
	if !accountcore.valid_name(account) {
		return error('supply one Vinix account name')
	}
	receipt := load_approved_fleet_receipt(directory, approved)!
	host := fleetcore.select_hosts(receipt.entries.map(it.host), [alias])![0]
	current := fleetcore.select_hosts(fleetcore.read_inventory(inventory)!, [alias])![0]
	if current != host { return error('${alias} differs from the reviewed inventory entry') }
	entry := receipt.entries.filter(it.host.name == alias)[0]
	if entry.report == '' { return error('${alias} has no enrollments for this authority') }
	report := select_review(entry.report, account)!
	accountcore.parse_ssh_directory_absence(report)!
	eprintln('Selected ${account} for ${host.name} (${host.user}@${host.address}:${host.port}), pinned ssh-ed25519 ${host.key}')
	print(report)
}
