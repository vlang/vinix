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

pub fn (record SshEnrollmentSnapshot) encode() string {
	return '${ssh_enrollment_header}\t${record.account}\t${record.uid}\t${record.principal}\t${record.fingerprint}\t${record.revision}\n'
}

fn valid_sha256_hex(value string) bool {
	return value.len == 64 && !value.bytes().any((it < `0` || it > `9`)
		&& (it < `a` || it > `f`))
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
		|| !valid_ssh_principal(principal) || fingerprint.len != 50
		|| !fingerprint.starts_with('SHA256:')
		|| fingerprint[7..].bytes().any((it < `a` || it > `z`) && (it < `A` || it > `Z`)
		&& (it < `0` || it > `9`) && it != `+` && it != `/`) || !valid_sha256_hex(revision) {
		return error('invalid SSH enrollment snapshot')
	}
	return SshEnrollmentSnapshot{account, uid, principal, fingerprint, revision}
}

// The administrator reviews the directory provenance before applying a result.
// Only an absence report can reach the local enrollment comparison.
pub fn parse_ssh_directory_absence(text string) !SshEnrollmentSnapshot {
	lines := text.split('\n')
	if lines.len != 8 || lines[0] != ssh_directory_review_header || lines[7] != ''
		|| !valid_review_field(lines[1], 'server\t', 259)
		|| !lines[2].starts_with('trust-sha256\t')
		|| !valid_sha256_hex(lines[2]['trust-sha256\t'.len..])
		|| !valid_review_field(lines[3], 'base\t', 512)
		|| lines[4] != 'result\tabsent' || lines[5] != 'directory-principal\t-' {
		return error('expected one reviewed SSH directory absence report')
	}
	return parse_ssh_enrollment_snapshot(lines[6] + '\n')
}
