// SPDX-License-Identifier: GPL-2.0-or-later
module main

import tools.packages.pkgprotocol
import x.json2

struct ReviewPackageState {
	action                      string
	version                     string
	installed_version           string
	permissions                 []string
	installed_permissions_known bool
	installed_permissions       []string
}

struct PackageReviewChange {
	id       string
	change   string
	previous ?ReviewPackageState
	current  ?ReviewPackageState
}

struct HostReviewComparison {
	host                 string
	previous_generation  u64
	current_generation   u64
	previous_fingerprint string
	current_fingerprint  string
	changes              []PackageReviewChange
}

struct ReviewComparison {
	format                 int = 1
	architecture           string
	lock_sha256            string
	previous_review_sha256 string
	current_review_sha256  string
	hosts                  []HostReviewComparison
}

fn same_review_permissions(previous []string, current []string) bool {
	return previous.len == current.len && previous.all(it in current)
}

fn same_review_package(previous pkgprotocol.ReviewPackage, current pkgprotocol.ReviewPackage) bool {
	return previous.action == current.action && previous.version == current.version
		&& previous.installed_version == current.installed_version
		&& previous.installed_permissions_known == current.installed_permissions_known
		&& same_review_permissions(previous.permissions, current.permissions)
		&& same_review_permissions(previous.installed_permissions, current.installed_permissions)
}

fn review_package_state(row pkgprotocol.ReviewPackage) ReviewPackageState {
	// Own the projected fields so the decoded review can be closed immediately.
	mut permissions := row.permissions.map(it.clone())
	mut installed := row.installed_permissions.map(it.clone())
	permissions.sort()
	installed.sort()
	return ReviewPackageState{
		action:                      row.action.clone()
		version:                     row.version.clone()
		installed_version:           row.installed_version.clone()
		permissions:                 permissions
		installed_permissions_known: row.installed_permissions_known
		installed_permissions:       installed
	}
}

fn review_changes(host string, previous pkgprotocol.Review, current pkgprotocol.Review) HostReviewComparison {
	mut changes := []PackageReviewChange{}
	mut before := 0
	mut after := 0
	// The decoder guarantees sorted, unique IDs. Preserved packages can enter
	// or leave a later proposal even while the pinned release remains the same.
	for before < previous.rows.len || after < current.rows.len {
		if after == current.rows.len || (before < previous.rows.len && previous.rows[before].id < current.rows[after].id) {
			old := previous.rows[before]
			changes << PackageReviewChange{ id: old.id.clone(), change: 'omitted', previous: review_package_state(old) }
			before++
			continue
		}
		if before == previous.rows.len || current.rows[after].id < previous.rows[before].id {
			new := current.rows[after]
			changes << PackageReviewChange{ id: new.id.clone(), change: 'added', current: review_package_state(new) }
			after++
			continue
		}
		old, new := previous.rows[before], current.rows[after]
		if !same_review_package(old, new) {
			changes << PackageReviewChange{
				id:       old.id.clone()
				change:   'changed'
				previous: review_package_state(old)
				current:  review_package_state(new)
			}
		}
		before++
		after++
	}
	return HostReviewComparison{
		host:                 host
		previous_generation:  previous.generation
		current_generation:   current.generation
		previous_fingerprint: previous.fingerprint.clone()
		current_fingerprint:  current.fingerprint.clone()
		changes:              changes
	}
}

fn checked_locked_review(entry Entry, versions map[string]string) !pkgprotocol.Review {
	// load_approved_receipt has already verified the requested deployment and
	// report schema. Its rows can include preserved packages outside the lock.
	mut review := pkgprotocol.decode_review(entry.report)!
	mut covered := 0
	for row in review.rows {
		if version := versions[row.id] {
			if version != row.version { break }
			covered++
		}
	}
	if covered != versions.len {
		review.close()
		return error('${entry.host.name} review differs from the complete locked package set')
	}
	return review
}

fn compare_reviews(args []string) !int {
	previous := load_approved_receipt(args[0], args[1]) or { return error('previous review: ${err.msg()}') }
	current := load_approved_receipt(args[2], args[3]) or { return error('current review: ${err.msg()}') }
	if previous.architecture != current.architecture || previous.lock_sha256 != current.lock_sha256
		|| previous.names != current.names {
		return error('fleet reviews use different architectures, deployment locks or requested roots')
	}
	versions := locked_versions(args[4], previous.lock_sha256, previous.architecture, previous.names)!
	mut before := previous.entries.clone()
	mut after := current.entries.clone()
	before.sort(a.host.name < b.host.name)
	after.sort(a.host.name < b.host.name)
	if before.map(it.host.name) != after.map(it.host.name) {
		return error('fleet reviews cover different host aliases')
	}
	mut hosts := []HostReviewComparison{cap: before.len}
	mut changed := false
	for index, entry in before {
		other := after[index]
		if entry.host != other.host {
			return error('${entry.host.name} differs between the pinned fleet inventory rows')
		}
		mut old := checked_locked_review(entry, versions) or { return error('previous review: ${err.msg()}') }
		defer { old.close() }
		mut new := checked_locked_review(other, versions) or { return error('current review: ${err.msg()}') }
		defer { new.close() }
		comparison := review_changes(entry.host.name, old, new)
		changed = changed || comparison.changes.len != 0
		hosts << comparison
	}
	println(json2.encode(ReviewComparison{
		architecture:           current.architecture
		lock_sha256:            current.lock_sha256
		previous_review_sha256: args[1]
		current_review_sha256:  args[3]
		hosts:                  hosts
	}))
	return if changed { 3 } else { 0 }
}
