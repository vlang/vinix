// SPDX-License-Identifier: GPL-2.0-or-later
module accountcore

pub const ssh_directory_review_header = 'vinix-ssh-reconciliation\t1'
const ssh_enrollment_header = 'vinix-ssh-enrollment\t1'

pub struct SshEnrollmentSnapshot {
pub:
	account     string
	uid         u32
	principal   string
	fingerprint string
	revision    string
}

pub struct SshDirectorySource {
pub:
	server       string
	trust_digest string
	base         string
}

pub struct SshDirectoryReview {
pub:
	source    SshDirectorySource
	result    string
	principal string
	snapshot  SshEnrollmentSnapshot
}

pub fn (record SshEnrollmentSnapshot) encode() string {
	return '${ssh_enrollment_header}\t${record.account}\t${record.uid}\t${record.principal}\t${record.fingerprint}\t${record.revision}\n'
}

pub fn (source SshDirectorySource) encode() string {
	return 'server\t${source.server}\ntrust-sha256\t${source.trust_digest}\nbase\t${source.base}'
}

pub fn (review SshDirectoryReview) encode() string {
	return '${ssh_directory_review_header}\n${review.source.encode()}\nresult\t${review.result}\ndirectory-principal\t${review.principal}\n${review.snapshot.encode()}'
}

pub fn valid_ssh_directory_principal(principal string) bool {
	return valid_ssh_principal(principal) && principal.count('@') == 1
		&& !principal.starts_with('@') && !principal.ends_with('@')
}

fn valid_sha256_hex(value string) bool {
	return value.len == 64 && !value.bytes().any((it < `0` || it > `9`)
		&& (it < `a` || it > `f`))
}

pub fn valid_ssh_authority_fingerprint(value string) bool {
	return value.len == 50 && value.starts_with('SHA256:')
		&& !value[7..].bytes().any((it < `a` || it > `z`) && (it < `A` || it > `Z`)
		&& (it < `0` || it > `9`) && it != `+` && it != `/`)
}

fn valid_review_field(line string, prefix string, limit int) bool {
	if !line.starts_with(prefix) || line.len <= prefix.len || line.len > prefix.len + limit {
		return false
	}
	value := line[prefix.len..]
	return valid_utf8(value) && !value.bytes().any(it < 32 || it == 127)
}

pub fn parse_ssh_enrollment_snapshot(text string) !SshEnrollmentSnapshot {
	if !text.starts_with(ssh_enrollment_header + '\t') || !text.ends_with('\n') {
		return error('expected one versioned SSH enrollment snapshot')
	}
	fields := text[ssh_enrollment_header.len + 1..text.len - 1].split('\t')
	if fields.len != 5 {
		return error('invalid SSH enrollment snapshot')
	}
	account, uid_text, principal, fingerprint, revision := fields[0], fields[1], fields[2], fields[3], fields[4]
	uid := uid_text.u32()
	if !valid_name(account) || uid_text != uid.str() || !is_person(User{ uid: uid })
		|| !valid_ssh_principal(principal) || !valid_ssh_authority_fingerprint(fingerprint)
		|| !valid_sha256_hex(revision) {
		return error('invalid SSH enrollment snapshot')
	}
	return SshEnrollmentSnapshot{account, uid, principal, fingerprint, revision}
}

pub fn parse_ssh_directory_review(text string) !SshDirectoryReview {
	lines := text.split('\n')
	if lines.len != 8 || lines[0] != ssh_directory_review_header || lines[7] != ''
		|| !lines[4].starts_with('result\t') || !lines[5].starts_with('directory-principal\t') {
		return error('expected one SSH directory review')
	}
	source := parse_ssh_directory_source(lines[1..4])!
	snapshot := parse_ssh_enrollment_snapshot(lines[6] + '\n')!
	result := lines[4]['result\t'.len..]
	principal := lines[5]['directory-principal\t'.len..]
	valid := match result {
		'absent' { principal == '-' }
		'match' { valid_ssh_directory_principal(principal) && principal == snapshot.principal }
		'drift' { valid_ssh_directory_principal(principal) && principal != snapshot.principal }
		else { false }
	}
	if !valid {
		return error('SSH directory result and principal disagree')
	}
	return SshDirectoryReview{
		source:    source
		result:    result
		principal: principal
		snapshot:  snapshot
	}
}

pub fn parse_ssh_directory_source(lines []string) !SshDirectorySource {
	if lines.len != 3 || !valid_review_field(lines[0], 'server\t', 259)
		|| !lines[1].starts_with('trust-sha256\t')
		|| !valid_sha256_hex(lines[1]['trust-sha256\t'.len..])
		|| !valid_review_field(lines[2], 'base\t', 512) {
		return error('invalid SSH directory source')
	}
	return SshDirectorySource{
		server:       lines[0]['server\t'.len..]
		trust_digest: lines[1]['trust-sha256\t'.len..]
		base:         lines[2]['base\t'.len..]
	}
}

// The administrator reviews the directory provenance before applying a result.
// Only an absence report can reach the local enrollment comparison.
pub fn parse_ssh_directory_absence(text string) !SshEnrollmentSnapshot {
	review := parse_ssh_directory_review(text) or {
		return error('expected one reviewed SSH directory absence report')
	}
	if review.result != 'absent' {
		return error('expected one reviewed SSH directory absence report')
	}
	return review.snapshot
}
