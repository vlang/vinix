// SPDX-License-Identifier: GPL-2.0-or-later
module main

import crypto.sha256
import os
import tools.fleet.fleetcore
import tools.packages.pkgcore
import tools.packages.pkgprotocol
import tools.sourcecommand
import x.json2

const audit_header = 'VINIX-FLEET-AUDIT-1'

struct SavedAudit {
	architecture string
	review_sha256 string
	lock_sha256 string
	sha256 string
	entries []Entry
}

fn locked_versions(path string, expected string, architecture string, reviewed_roots []string) !map[string]string {
	text := pkgcore.read_metadata(path)!
	if sha256.hexhash(text) != expected { return error('the local deployment lock differs from the approved SHA-256') }
	mut deployment := pkgprotocol.decode_deployment_document(text)!
	defer { deployment.close() }
	if deployment.format != 2 || deployment.architecture != architecture || deployment.locked.len == 0 {
		return error('expected a nonempty format-2 deployment lock for ${architecture}')
	}
	mut roots := deployment.packages.clone()
	roots.sort()
	validate_names(roots)!
	if reviewed_roots.len != 0 && roots != reviewed_roots {
		return error('the local deployment lock roots differ from the approved receipt')
	}
	mut versions := map[string]string{}
	for pin in deployment.locked {
		if !pkgcore.identifier(pin.id) || pin.id in versions || pin.architecture !in [architecture, 'all']
			|| !pkgcore.identifier(pin.repository) || !pkgcore.digest_valid(pin.public_key)
			|| !pkgcore.digest_valid(pin.metadata_sha256) || pin.minimum_sequence == 0 {
			return error('invalid or duplicate locked package: ${pin.id}')
		}
		pkgcore.version_parts(pin.version)!
		versions[pin.id] = pin.version.clone()
	}
	if roots.any(it !in versions) { return error('deployment lock omits a requested root') }
	return versions
}

fn covers_lock(report pkgprotocol.DeploymentAudit, versions map[string]string) bool {
	return report.rows.len == versions.len && report.rows.all(it.id in versions
		&& it.expected_version == versions[it.id])
}

fn request_complete_audit(ssh string, pins string, receipt Receipt, host fleetcore.Host,
	versions map[string]string) !pkgprotocol.DeploymentAudit {
	mut report := request_audit(ssh, pins, receipt, host)!
	if !covers_lock(report, versions) {
		report.close()
		return error('${host.name} audit differs from the complete locked package set')
	}
	return report
}

struct AuditHostStatus {
	host   string
	status string
}

struct FleetAuditStatus {
	format        int = 1
	architecture  string
	review_sha256 string
	lock_sha256   string
	hosts         []AuditHostStatus
}

fn audit_all(args []string) !int {
	receipt, hosts := approved_hosts(args[0], args[1], args[2], [])!
	versions := locked_versions(args[3], receipt.lock_sha256, receipt.architecture, receipt.names)!
	ssh := os.find_abs_path_of_executable('ssh')!
	work := sourcecommand.temporary('vinix-fleet')!
	defer { os.rmdir_all(work) or {} }
	pins := fleetcore.ssh_pins(work, hosts)!
	mut statuses := []AuditHostStatus{cap: hosts.len}
	mut code := 0
	for host in hosts {
		mut report := request_complete_audit(ssh, pins, receipt, host, versions) or {
			eprintln('vinix-fleet: ${err}')
			statuses << AuditHostStatus{host.name, 'unavailable'}
			code = 1
			continue
		}
		statuses << AuditHostStatus{host.name, if report.matches { 'match' } else { 'drift' }}
		if !report.matches && code == 0 { code = 3 }
		report.close()
	}
	println(json2.encode(FleetAuditStatus{
		architecture: receipt.architecture
		review_sha256: args[2]
		lock_sha256: receipt.lock_sha256
		hosts: statuses
	}))
	return code
}

fn save_audit(args []string) !int {
	receipt, hosts := approved_hosts(args[0], args[1], args[2], args[5..])!
	versions := locked_versions(args[3], receipt.lock_sha256, receipt.architecture, receipt.names)!
	if os.exists(args[4]) || os.is_link(args[4]) { return error('choose a new audit directory') }
	ssh := os.find_abs_path_of_executable('ssh')!
	work := sourcecommand.temporary('vinix-fleet')!
	defer { os.rmdir_all(work) or {} }
	pins := fleetcore.ssh_pins(work, hosts)!
	mut entries := []Entry{cap: hosts.len}
	mut matches := true
	for host in hosts {
		mut report := request_complete_audit(ssh, pins, receipt, host, versions)!
		defer { report.close() }
		encoded := json2.encode(report)
		if encoded.len > ssh_report_limit { return error('${host.name} audit exceeds the fleet report limit') }
		matches = matches && report.matches
		entries << Entry{host: host, report: encoded}
	}
	text := receipt_lines(audit_header, [receipt.architecture, args[2], receipt.lock_sha256], entries)!
	fleetcore.write_audit(args[4], text)!
	println('Captured ${entries.len} host audits. Audit SHA-256 ${sha256.hexhash(text)}')
	return if matches { 0 } else { 3 }
}

fn load_audit(directory string, expected string) !SavedAudit {
	if expected != '' && !pkgcore.digest_valid(expected) { return error('supply a complete audit SHA-256') }
	fleetcore.private_directory(directory)!
	text := pkgcore.read_metadata(os.join_path(directory, fleetcore.audit_file))!
	digest := sha256.hexhash(text)
	if expected != '' && digest != expected { return error('the audit differs from the approved SHA-256') }
	lines := split_receipt(text, audit_header)!
	fields := lines[1].split_nth('\t', 4)
	if fields.len != 3 || fields[0] !in ['aarch64', 'x86_64']! || !pkgcore.digest_valid(fields[1])
		|| !pkgcore.digest_valid(fields[2]) {
		return error('invalid fleet audit header fields')
	}
	return SavedAudit{architecture: fields[0], review_sha256: fields[1], lock_sha256: fields[2],
		sha256: digest, entries: parse_entries(lines[2..])!}
}

fn checked_saved_report(audit SavedAudit, entry Entry, versions map[string]string) !pkgprotocol.DeploymentAudit {
	mut report := pkgprotocol.decode_deployment_audit(entry.report)!
	if report.architecture != audit.architecture || report.deployment_sha256 != audit.lock_sha256
		|| !covers_lock(report, versions) {
		report.close()
		return error('${entry.host.name} audit differs from the complete locked package set')
	}
	return report
}

fn inspect_audit(directory string, path string, expected string) !int {
	audit := load_audit(directory, expected)!
	versions := locked_versions(path, audit.lock_sha256, audit.architecture, [])!
	mut states := []string{cap: audit.entries.len}
	mut matches := true
	for entry in audit.entries {
		mut report := checked_saved_report(audit, entry, versions)!
		defer { report.close() }
		states << if report.matches { 'match' } else { 'drift' }
		matches = matches && report.matches
	}
	println('Audit SHA-256 ${audit.sha256}')
	println('Approved fleet receipt SHA-256 ${audit.review_sha256}')
	println('Deployment lock SHA-256 ${audit.lock_sha256}')
	for i, entry in audit.entries {
		host := entry.host
		println('\n${host.name} ${host.user}@${host.address}:${host.port} ${host.lock_path}')
		println('Pinned host key ssh-ed25519 ${host.key}')
		println('${host.name} ${states[i]} ${entry.report}')
	}
	return if matches { 0 } else { 3 }
}
