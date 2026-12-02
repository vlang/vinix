// SPDX-License-Identifier: GPL-2.0-or-later
module main

import accountcore

const batch_review_header = 'vinix-ssh-reconciliation-batch\t1\t'
const review_line_count = 7

fn validate_snapshot_batch(snapshots []accountcore.SshEnrollmentSnapshot) ! {
	if snapshots.len == 0 || snapshots.len > accountcore.max_ssh_reconciliation_batch {
		return error('LDAP review requires 1 to ${accountcore.max_ssh_reconciliation_batch} snapshots')
	}
	mut names := map[string]bool{}
	mut uids := map[u32]bool{}
	for snapshot in snapshots {
		if !accountcore.valid_ssh_directory_principal(snapshot.principal) {
			return error('enrollment for ${snapshot.account} must have a directory mail principal')
		}
		if snapshot.account in names || snapshot.uid in uids {
			return error('duplicate account name or UID in LDAP review batch')
		}
		names[snapshot.account] = true
		uids[snapshot.uid] = true
	}
}

fn parse_snapshot_batch(text string) ![]accountcore.SshEnrollmentSnapshot {
	lines := text.split('\n')
	if lines.len < 2 || lines.len > accountcore.max_ssh_reconciliation_batch + 1
		|| lines.last() != '' {
		return error('expected 1 to ${accountcore.max_ssh_reconciliation_batch} complete enrollment lines')
	}
	mut snapshots := []accountcore.SshEnrollmentSnapshot{cap: lines.len - 1}
	for line in lines[..lines.len - 1] {
		snapshots << accountcore.parse_ssh_enrollment_snapshot(line + '\n')!
	}
	validate_snapshot_batch(snapshots)!
	return snapshots
}

fn review_batch(directory Directory, snapshots []accountcore.SshEnrollmentSnapshot) !string {
	mut result := ['${batch_review_header}${snapshots.len}\n']
	for snapshot in snapshots {
		review := directory.reconcile(snapshot) or { return error('${snapshot.account}: ${err.msg()}') }
		result << review.encode()
	}
	return result.join('')
}

fn parse_review_batch(text string) ![]accountcore.SshDirectoryReview {
	lines := text.split('\n')
	if lines.len < 2 || !lines[0].starts_with(batch_review_header) || lines.last() != '' {
		return error('expected a complete versioned LDAP review batch')
	}
	count_text := lines[0][batch_review_header.len..]
	count := count_text.int()
	if count < 1 || count > accountcore.max_ssh_reconciliation_batch || count_text != count.str()
		|| lines.len != count * review_line_count + 2 {
		return error('LDAP review batch count does not match its reports')
	}
	mut reviews := []accountcore.SshDirectoryReview{cap: count}
	mut source := accountcore.SshDirectorySource{}
	for index in 0 .. count {
		start := 1 + index * review_line_count
		review := accountcore.parse_ssh_directory_review(lines[start..start + review_line_count].join('\n') + '\n')!
		if index == 0 {
			source = review.source
		} else if source != review.source {
			return error('LDAP review batch mixes directory sources')
		}
		reviews << review
	}
	validate_snapshot_batch(reviews.map(it.snapshot))!
	return reviews
}

fn select_review(text string, account string) !string {
	for review in parse_review_batch(text)! {
		if review.snapshot.account == account { return review.encode() }
	}
	return error('the LDAP review batch has no report for ${account}')
}
