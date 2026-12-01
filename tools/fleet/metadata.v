// SPDX-License-Identifier: GPL-2.0-or-later
module main

import crypto.sha256
import encoding.base64
import os
import strconv
import tools.packages.pkgcore
import tools.packages.pkgprotocol

const inventory_limit = 64
const batch_limit = 8
const receipt_header = 'VINIX-FLEET-1'
const receipt_file = 'review.tsv'

struct Host {
	name      string
	address   string
	port      int
	user      string
	key       string
	lock_path string
}

fn (host Host) alias() string { return 'vinix-fleet-${host.name}' }

fn (host Host) row() string {
	return [host.name, host.address, host.port.str(), host.user, host.key, host.lock_path].join('\t')
}

struct Entry {
	host   Host
	report string
}

struct Receipt {
	architecture string
	lock_sha256  string
	names        []string
	entries      []Entry
}

fn alpha_numeric(byte u8) bool {
	return (byte >= `a` && byte <= `z`) || (byte >= `A` && byte <= `Z`) || (byte >= `0` && byte <= `9`)
}

fn safe_path(path string) bool {
	return path.starts_with('/') && pkgcore.relative_path(path[1..]) && path.len <= 256
		&& path.bytes().all(alpha_numeric(it) || it in [u8(`/`), `-`, `_`, `.`])
}

fn valid_address(address string) bool {
	if address.len == 0 || address.len > 253 { return false }
	for label in address.split('.') {
		if label.len == 0 || label.len > 63 || !alpha_numeric(label[0]) || !alpha_numeric(label[label.len - 1])
			|| !label.bytes().all(alpha_numeric(it) || it == `-`) {
			return false
		}
	}
	return true
}

fn valid_host_key(key string) bool {
	if key.len != 68 { return false }
	wire := base64.decode(key)
	return wire.len == 51 && wire[..19].bytestr() == '\x00\x00\x00\x0bssh-ed25519\x00\x00\x00\x20'
		&& base64.encode(wire) == key
}

fn parse_host(fields []string) !Host {
	if fields.len != 6 { return error('inventory rows must have six tab-separated fields') }
	name, address, user, key, path := fields[0], fields[1], fields[3], fields[4], fields[5]
	if !pkgcore.identifier(name) || name.len > 48 || !valid_address(address) || !pkgcore.identifier(user)
		|| user.len > 32 || user == 'root' || !user.bytes().all(alpha_numeric(it) || it in [
		u8(`_`),
		`-`,
	])
		|| !valid_host_key(key) || !safe_path(path) {
		return error('invalid fleet host name, address, account, host key or lock path')
	}
	port := strconv.parse_int(fields[2], 10, 32) or { return error('${name}: invalid SSH port') }
	if port <= 0 || port > 65535 || port.str() != fields[2] {
		return error('${name}: invalid SSH port')
	}
	return Host{ name: name, address: address, port: int(port), user: user, key: key, lock_path: path }
}

fn validate_hosts(hosts []Host) ! {
	mut by_name := map[string]bool{}
	mut by_endpoint := map[string]bool{}
	mut by_key := map[string]bool{}
	for host in hosts {
		endpoint := '${host.address.to_lower()}:${host.port}'
		if host.name in by_name || endpoint in by_endpoint || host.key in by_key {
			return error('duplicate fleet host name, endpoint or host key')
		}
		by_name[host.name] = true
		by_endpoint[endpoint] = true
		by_key[host.key] = true
	}
}

fn read_inventory(path string) ![]Host {
	text := pkgcore.read_metadata(path)!
	if text.len == 0 || text.len > 64 * 1024 { return error('invalid fleet inventory size') }
	mut hosts := []Host{}
	for line in text.split('\n') {
		if line == '' || line.starts_with('#') { continue }
		if hosts.len == inventory_limit { return error('fleet inventory has too many hosts') }
		hosts << parse_host(line.split_nth('\t', 7))!
	}
	if hosts.len == 0 { return error('fleet inventory has no hosts') }
	validate_hosts(hosts)!
	return hosts
}

fn select_hosts(hosts []Host, names []string) ![]Host {
	if names.len == 0 || names.len > batch_limit {
		return error('select one to ${batch_limit} named fleet hosts')
	}
	mut selected := []Host{cap: names.len}
	for name in names {
		if !pkgcore.identifier(name) || selected.any(it.name == name) {
			return error('select distinct host names from the fleet inventory or receipt')
		}
		matches := hosts.filter(it.name == name)
		if matches.len != 1 {
			return error('${name} is absent from the fleet inventory or receipt')
		}
		selected << matches[0]
	}
	return selected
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

fn checked_review(host Host, report string, architecture string, names []string) !pkgprotocol.Review {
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

fn private_directory(directory string) ! {
	info := os.lstat(directory)!
	if info.get_filetype() != .directory || info.uid != os.geteuid() || info.mode & 0o777 != 0o700 {
		return error('use a private fleet receipt directory owned by the calling account')
	}
}

fn write_receipt(directory string, text string) ! {
	os.mkdir(directory, mode: 0o700)!
	private_directory(directory) or {
		os.rmdir(directory) or {}
		return err
	}
	pkgcore.atomic_write_new(os.join_path(directory, receipt_file), text) or {
		os.rmdir(directory) or {}
		return err
	}
}

fn parse_receipt(text string) !Receipt {
	if text.len == 0 || text.len > receipt_limit || !text.ends_with('\n') {
		return error('invalid fleet receipt size or terminator')
	}
	lines := text[..text.len - 1].split_nth('\n', batch_limit + 3)
	if lines.len < 3 || lines.len > batch_limit + 2 || lines[0] != receipt_header {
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
		host := parse_host(fields[..6])!
		report := base64.decode_str(fields[6])
		if base64.encode_str(report) != fields[6] {
			return error('invalid fleet receipt report encoding')
		}
		mut review := checked_review(host, report, header[0], names)!
		review.close()
		entries << Entry{ host: host, report: report }
	}
	validate_hosts(entries.map(it.host))!
	return Receipt{ architecture: header[0], lock_sha256: header[1], names: names, entries: entries }
}

fn load_receipt(directory string) !(Receipt, string) {
	private_directory(directory)!
	text := pkgcore.read_metadata(os.join_path(directory, receipt_file))!
	return parse_receipt(text)!, sha256.hexhash(text)
}
