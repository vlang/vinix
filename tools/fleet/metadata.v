// SPDX-License-Identifier: GPL-2.0-or-later
module main

import crypto.sha256
import encoding.base64
import os
import tools.fleet.fleetcore
import tools.packages.pkgcore
import tools.packages.pkgprotocol

const receipt_header = 'VINIX-FLEET-1'

struct Entry {
	host   fleetcore.Host
	report string
}

struct Receipt {
	architecture string
	lock_sha256  string
	names        []string
	entries      []Entry
}

fn validate_names(names []string) ! {
	if names.len == 0 || names.len > 4096 { return error('invalid fleet deployment roots') }
	for i, name in names {
		if !pkgcore.identifier(name) || (i > 0 && names[i - 1] >= name) {
			return error('invalid or duplicate fleet deployment root')
		}
	}
}

fn audit_covers_roots(rows []pkgprotocol.DeploymentAuditRow, names []string) bool {
	mut covered := map[string]bool{}
	for row in rows {
		if row.expected_version != '' { covered[row.id] = true }
	}
	return names.all(it in covered)
}

fn checked_review(host fleetcore.Host, report string, architecture string, names []string) !pkgprotocol.Review {
	if report.len > ssh_report_limit {
		return error('${host.name} review exceeds the fleet report limit')
	}
	mut review := pkgprotocol.decode_review(report) or { return error('${host.name} returned an invalid review: ${err}') }
	if review.operation != 'deploy-add' || review.architecture != architecture
		|| review.names != names || review.rows.any(it.action == 'remove') {
		review.close()
		return error('${host.name} did not review the requested additions')
	}
	return review
}

fn receipt_text(receipt Receipt) !string {
	mut lines := [receipt_header,
		[receipt.architecture, receipt.lock_sha256, receipt.names.join(',')].join('\t')]
	for entry in receipt.entries {
		lines << entry.host.row() + '\t' + base64.encode_str(entry.report)
	}
	text := lines.join('\n') + '\n'
	if text.len > receipt_limit { return error('fleet receipt exceeds its size limit') }
	return text
}

fn parse_receipt(text string) !Receipt {
	if text.len == 0 || text.len > receipt_limit || !text.ends_with('\n') {
		return error('invalid fleet receipt size or terminator')
	}
	lines := text[..text.len - 1].split_nth('\n', fleetcore.batch_limit + 3)
	if lines.len < 3 || lines.len > fleetcore.batch_limit + 2 || lines[0] != receipt_header {
		return error('invalid fleet receipt header or host count')
	}
	header := lines[1].split_nth('\t', 4)
	if header.len != 3 || header[0] !in ['aarch64', 'x86_64']! || !pkgcore.digest_valid(header[1]) {
		return error('invalid fleet receipt deployment fields')
	}
	names := header[2].split_nth(',', 4097)
	validate_names(names)!
	mut entries := []Entry{}
	for line in lines[2..] {
		fields := line.split_nth('\t', 8)
		if fields.len != 7 || fields[6].len > (ssh_report_limit + 2) / 3 * 4 {
			return error('invalid fleet receipt host row or report size')
		}
		host := fleetcore.parse_host(fields[..6])!
		report := base64.decode_str(fields[6])
		if base64.encode_str(report) != fields[6] {
			return error('invalid fleet receipt report encoding')
		}
		mut review := checked_review(host, report, header[0], names)!
		review.close()
		entries << Entry{ host: host, report: report }
	}
	fleetcore.validate_hosts(entries.map(it.host))!
	return Receipt{ architecture: header[0], lock_sha256: header[1], names: names, entries: entries }
}

fn load_receipt(directory string) !(Receipt, string) {
	fleetcore.private_directory(directory)!
	text := pkgcore.read_metadata(os.join_path(directory, fleetcore.receipt_file))!
	return parse_receipt(text)!, sha256.hexhash(text)
}
