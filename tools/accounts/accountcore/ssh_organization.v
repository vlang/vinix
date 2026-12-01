// SPDX-License-Identifier: GPL-2.0-or-later
module accountcore

import crypto.sha256
import encoding.base64

const ssh_ca_algorithm = 'ssh-ed25519'
const ssh_ca_header = [u8(0), 0, 0, 11, `s`, `s`, `h`, `-`, `e`, `d`, `2`, `5`, `5`, `1`, `9`,
	0, 0, 0, 32]!
const ssh_ca_options = 'restrict,pty,cert-authority,principals="'
const ssh_enrollment_generation = ' vinix-enrollment='
pub const max_ssh_ca_input = 1024

pub struct SshOrganizationIdentity {
pub:
	principal   string
	fingerprint string
}

// Accept a case-sensitive principal that can be stored in an enrollment.
pub fn valid_ssh_principal(principal string) bool {
	if principal.len == 0 || principal.len > 128 {
		return false
	}
	for ch in principal {
		if !((ch >= `a` && ch <= `z`) || (ch >= `A` && ch <= `Z`) || (ch >= `0` && ch <= `9`)
			|| ch in [u8(`-`), `_`, `.`, `@`, `+`]!) {
			return false
		}
	}
	return true
}

// Return the canonical OpenSSH Ed25519 key and its SHA256 fingerprint.
pub fn ssh_ed25519_public_key(public_key string) !(string, string) {
	if public_key.len > max_ssh_ca_input {
		return error('SSH Ed25519 public key is too large')
	}
	line := public_key.trim_right('\r\n')
	for ch in line {
		if (ch < 0x20 && ch != `\t`) || ch == 0x7f {
			return error('expected one OpenSSH Ed25519 public key')
		}
	}
	fields := line.fields()
	if fields.len < 2 || fields[0] != ssh_ca_algorithm || fields[1].len != 68 {
		return error('expected an OpenSSH Ed25519 public key')
	}
	blob := base64.decode(fields[1])
	if blob.len != 51 || base64.encode(blob) != fields[1] {
		return error('invalid SSH Ed25519 public key encoding')
	}
	for i, ch in ssh_ca_header {
		if blob[i] != ch {
			return error('invalid SSH Ed25519 public key format')
		}
	}
	return ssh_ca_algorithm + ' ' + fields[1], ssh_key_fingerprint(blob)
}

fn ssh_key_fingerprint(blob []u8) string {
	return 'SHA256:' + base64.encode(sha256.sum(blob)).trim_right('=')
}

pub fn (identity SshOrganizationIdentity) pinned_authority(public_key string) !string {
	if !valid_ssh_principal(identity.principal) {
		return error('invalid organization SSH principal')
	}
	key, fingerprint := ssh_ed25519_public_key(public_key)!
	if fingerprint != identity.fingerprint {
		return error('SSH authority public key does not match the expected SHA256 fingerprint')
	}
	return key
}

fn organization_ssh_line(principal string, public_key string, expected_hash string) !string {
	identity := SshOrganizationIdentity{ principal: principal, fingerprint: expected_hash }
	key := identity.pinned_authority(public_key)!
	return ssh_ca_options + principal + '" ' + key + '\n'
}

fn decode_organization_ssh(text string) !SshOrganizationIdentity {
	if !text.starts_with(ssh_ca_options) || !text.ends_with('\n') {
		return error('unrecognized organization SSH enrollment')
	}
	mut line := text
	if marker := text.index(ssh_enrollment_generation) {
		generation := text[marker + ssh_enrollment_generation.len..text.len - 1]
		if generation.len != 32 || generation.bytes().any((it < `0` || it > `9`)
			&& (it < `a` || it > `f`)) {
			return error('invalid organization SSH enrollment generation')
		}
		line = text[..marker] + '\n'
	}
	separator := line.index_after('" ', ssh_ca_options.len) or {
		return error('unrecognized organization SSH principal')
	}
	principal := line[ssh_ca_options.len..separator]
	_, fingerprint := ssh_ed25519_public_key(line[separator + 2..])!
	if organization_ssh_line(principal, line[separator + 2..], fingerprint)! != line {
		return error('unrecognized organization SSH enrollment')
	}
	return SshOrganizationIdentity{
		principal:   principal
		fingerprint: fingerprint
	}
}
