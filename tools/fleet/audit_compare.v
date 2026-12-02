// SPDX-License-Identifier: GPL-2.0-or-later
module main

import tools.packages.pkgcore
import tools.packages.pkgprotocol
import x.json2

struct PackageAuditState {
	status string
	installed_version string
	differences []string
}

struct PackageAuditChange {
	id string
	expected_version string
	change string
	previous PackageAuditState
	current PackageAuditState
}

struct HostAuditComparison {
	host string
	previous_generation u64
	current_generation u64
	previous_matches bool
	current_matches bool
	changes []PackageAuditChange
}

struct AuditComparison {
	format int = 1
	architecture string
	review_sha256 string
	lock_sha256 string
	previous_audit_sha256 string
	current_audit_sha256 string
	current_matches bool
	hosts []HostAuditComparison
}

fn package_audit_state(row pkgprotocol.DeploymentAuditRow) PackageAuditState {
	return PackageAuditState{status: row.status.clone(), installed_version: row.installed_version.clone(),
		differences: row.differences.map(it.clone())}
}

fn audit_changes(host string, previous pkgprotocol.DeploymentAudit, current pkgprotocol.DeploymentAudit) HostAuditComparison {
	mut changes := []PackageAuditChange{}
	// Both reports have passed exact lock coverage and the row decoder
	// requires sorted, unique package IDs.
	for index, old in previous.rows {
		new := current.rows[index]
		if old == new { continue }
		change := if new.status == 'match' {
			'resolved'
		} else if old.status == 'match' {
			'introduced'
		} else {
			'changed'
		}
		changes << PackageAuditChange{id: old.id.clone(), expected_version: old.expected_version.clone(),
			change: change, previous: package_audit_state(old), current: package_audit_state(new)}
	}
	return HostAuditComparison{host: host, previous_generation: previous.generation,
		current_generation: current.generation, previous_matches: previous.matches,
		current_matches: current.matches, changes: changes}
}

fn compare_audit(args []string) !int {
	if !pkgcore.digest_valid(args[1]) || !pkgcore.digest_valid(args[3]) {
		return error('supply both complete audit SHA-256 values')
	}
	previous := load_audit(args[0], args[1]) or { return error('previous audit: ${err.msg()}') }
	current := load_audit(args[2], args[3]) or { return error('current audit: ${err.msg()}') }
	if previous.architecture != current.architecture || previous.lock_sha256 != current.lock_sha256 {
		return error('fleet audits use different architectures or deployment locks')
	}
	if previous.review_sha256 != current.review_sha256 {
		return error('fleet audits use different approved fleet receipts')
	}
	mut before := previous.entries.clone()
	mut after := current.entries.clone()
	before.sort(a.host.name < b.host.name)
	after.sort(a.host.name < b.host.name)
	if before.map(it.host.name) != after.map(it.host.name) {
		return error('fleet audits cover different host aliases')
	}
	versions := locked_versions(args[4], previous.lock_sha256, previous.architecture, [])!
	mut hosts := []HostAuditComparison{cap: before.len}
	mut matches := true
	for index, entry in before {
		other := after[index]
		if entry.host != other.host {
			return error('${entry.host.name} differs between the pinned fleet inventory rows')
		}
		mut old := checked_saved_report(previous, entry, versions) or { return error('previous audit: ${err.msg()}') }
		defer { old.close() }
		mut new := checked_saved_report(current, other, versions) or { return error('current audit: ${err.msg()}') }
		defer { new.close() }
		hosts << audit_changes(entry.host.name, old, new)
		matches = matches && new.matches
	}
	println(json2.encode(AuditComparison{architecture: previous.architecture,
		review_sha256: previous.review_sha256, lock_sha256: previous.lock_sha256,
		previous_audit_sha256: previous.sha256, current_audit_sha256: current.sha256,
		current_matches: matches, hosts: hosts}))
	return if matches { 0 } else { 3 }
}
