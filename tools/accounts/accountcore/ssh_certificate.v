// SPDX-License-Identifier: GPL-2.0-or-later
module accountcore

import encoding.base64
import encoding.binary
import tools.packages.signing

const ssh_user_certificate_algorithm = 'ssh-ed25519-cert-v01@openssh.com'
const ssh_user_certificate_type = u32(1)
const max_ssh_certificate_input = 4096

pub struct SshCertificateValidity {
pub:
	serial           u64
	valid_after      u64
	valid_before     u64
	critical_options bool
}

pub struct SshCertificateIssuance {
pub:
	subject      string
	key_id       string
	serial       u64
	valid_after  u64
	valid_before u64
}

struct CertificateReader {
	bytes []u8
mut:
	offset int
}

fn (mut wire CertificateReader) take(length int) ![]u8 {
	if length < 0 || length > wire.bytes.len - wire.offset {
		return error('truncated SSH certificate')
	}
	start := wire.offset
	wire.offset += length
	return wire.bytes[start..wire.offset]
}

fn (mut wire CertificateReader) field() ![]u8 {
	length := binary.big_endian_u32(wire.take(4)!)
	if length > u32(wire.bytes.len - wire.offset) {
		return error('truncated SSH certificate field')
	}
	return wire.take(int(length))
}

// The OpenSSH v01 format signs the serialized certificate up to the CA
// key. The following signature frame holds its algorithm and raw signature.
// Session-specific restrictions remain the responsibility of sshd.
pub fn (identity SshOrganizationIdentity) check_certificate(input string, now u64) !SshCertificateValidity {
	return identity.read_certificate(input, now, none)
}

// The workstation issuer checks that the signed bytes reproduce the request
// and carry only the PTY extension before publishing the certificate.
pub fn (identity SshOrganizationIdentity) check_issued_certificate(input string, now u64, issuance SshCertificateIssuance) !SshCertificateValidity {
	return identity.read_certificate(input, now, issuance)
}

fn (identity SshOrganizationIdentity) read_certificate(input string, now u64, expected ?SshCertificateIssuance) !SshCertificateValidity {
	if input.len > max_ssh_certificate_input {
		return error('SSH user certificate is too large')
	}
	line := input.trim_right('\r\n')
	if line.bytes().any((it < 0x20 && it != `\t`) || it == 0x7f) {
		return error('expected one OpenSSH certificate line')
	}
	fields := line.fields()
	if fields.len < 2 || fields[0] != ssh_user_certificate_algorithm {
		return error('expected an OpenSSH Ed25519 user certificate')
	}
	blob := base64.decode(fields[1])
	if base64.encode(blob) != fields[1] {
		return error('invalid SSH certificate encoding')
	}
	mut wire := CertificateReader{ bytes: blob }
	if wire.field()!.bytestr() != ssh_user_certificate_algorithm {
		return error('unexpected SSH certificate algorithm')
	}
	_ = wire.field()! // nonce
	subject := wire.field()!
	if subject.len != 32 {
		return error('invalid SSH certificate subject key')
	}
	serial := binary.big_endian_u64(wire.take(8)!)
	if binary.big_endian_u32(wire.take(4)!) != ssh_user_certificate_type {
		return error('expected a user certificate')
	}
	key_id := wire.field()!
	mut principals := CertificateReader{ bytes: wire.field()! }
	mut principal_found := false
	mut principal_count := 0
	for principals.offset < principals.bytes.len {
		principal := principals.field()!
		principal_count++
		if principal.bytestr() == identity.principal {
			principal_found = true
		}
	}
	valid_after := binary.big_endian_u64(wire.take(8)!)
	valid_before := binary.big_endian_u64(wire.take(8)!)
	critical_options := wire.field()!.len > 0
	extensions := wire.field()!
	reserved := wire.field()!
	ca := wire.field()!
	if ca.len != ssh_ca_header.len + signing.public_key_size || ca[..ssh_ca_header.len] != ssh_ca_header[..] {
		return error('expected an Ed25519 certificate signing authority')
	}
	if ssh_key_fingerprint(ca) != identity.fingerprint {
		return error('SSH certificate authority does not match the enrolled fingerprint')
	}
	signed_end := wire.offset
	mut signature := CertificateReader{ bytes: wire.field()! }
	if wire.offset != blob.len || signature.field()!.bytestr() != ssh_ca_algorithm {
		return error('invalid SSH certificate signature frame')
	}
	proof := signature.field()!
	if signature.offset != signature.bytes.len
		|| !(signing.verify(signing.PublicKey(ca[ssh_ca_header.len..]), blob[..signed_end], proof) or { false }) {
		return error('invalid SSH certificate signature')
	}
	if !principal_found {
		return error('SSH certificate does not name the enrolled principal')
	}
	if valid_before == max_u64 || valid_after >= valid_before {
		return error('SSH certificate needs a finite validity interval')
	}
	if now < valid_after {
		return error('SSH certificate is not yet valid')
	}
	if now >= valid_before {
		return error('SSH certificate has expired')
	}
	if issuance := expected {
		canonical, _ := ssh_ed25519_public_key(issuance.subject)!
		key := base64.decode(canonical.all_after(' '))
		if subject != key[ssh_ca_header.len..] || key_id.bytestr() != issuance.key_id
			|| principal_count != 1 || serial != issuance.serial || valid_after != issuance.valid_after
			|| valid_before != issuance.valid_before || critical_options || reserved.len != 0 {
			return error('signed SSH certificate differs from the issuance request')
		}
		mut policy := CertificateReader{ bytes: extensions }
		if policy.field()!.bytestr() != 'permit-pty' || policy.field()!.len != 0
			|| policy.offset != extensions.len {
			return error('signed SSH certificate has unexpected extensions')
		}
	}
	return SshCertificateValidity{
		serial:           serial
		valid_after:      valid_after
		valid_before:     valid_before
		critical_options: critical_options
	}
}
