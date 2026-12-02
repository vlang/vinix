// SPDX-License-Identifier: GPL-2.0-or-later
module accountcore

import crypto.rand
import crypto.sha256

#include <errno.h>
#include <fcntl.h>
#include <stdio.h>
#include <sys/stat.h>
#include <unistd.h>

fn C.openat(int, &char, int, ...int) int
fn C.mkdirat(int, &char, u32) int
fn C.renameat(int, &char, int, &char) int
fn C.unlinkat(int, &char, int) int

fn (s Store) ssh_dir(parent int, name string, may_be_missing bool) !int {
	fd := C.openat(parent, name.str, C.O_RDONLY | C.O_DIRECTORY | C.O_NOFOLLOW | C.O_CLOEXEC)
	if fd < 0 {
		if C.errno == C.ENOENT && may_be_missing {
			return -1
		}
		return error('cannot open organization SSH directory ${name}')
	}
	mut info := C.stat{}
	if C.fstat(fd, &info) != 0 || info.st_mode & 0o022 != 0
		|| (info.st_uid != 0 && (s.owned || info.st_uid != u32(C.geteuid()))) {
		C.close(fd)
		return error('organization SSH directory ${name} must have a trusted owner and permissions')
	}
	return fd
}

fn (s Store) open_organization_ssh_dir(create bool) !int {
	etc := s.ssh_dir(C.AT_FDCWD, s.etc, false)!
	defer { C.close(etc) }
	ssh := s.ssh_dir(etc, 'ssh', !create)!
	if ssh < 0 {
		return -1
	}
	defer { C.close(ssh) }
	if create {
		if C.mkdirat(ssh, c'vinix-organization', 0o755) != 0 {
			if C.errno != C.EEXIST {
				return error('cannot create organization SSH directory')
			}
		} else {
			dir := s.ssh_dir(ssh, 'vinix-organization', false)!
			defer { C.close(dir) }
			if C.fchmod(dir, 0o755) != 0 || C.fsync(dir) != 0 || C.fsync(ssh) != 0 {
				return error('cannot persist new organization SSH directory')
			}
		}
	}
	return s.ssh_dir(ssh, 'vinix-organization', !create)
}

fn ssh_identity_name(user User) !string {
	if !is_person(user) || !valid_name(user.name) {
		return error('SSH enrollment requires an ordinary Vinix account')
	}
	return '${user.uid}-${user.name}'
}

// Writers hold the same exclusive account store lock as user administration.
pub fn (s Store) enroll_organization_ssh(user User, principal string, public_key string, fingerprint string) ! {
	name := ssh_identity_name(user)!
	line := organization_ssh_line(principal, public_key, fingerprint)!
	// Store a new generation in the authorized_keys comment. Restaging the
	// same CA and principal must invalidate even an otherwise identical review.
	generation := rand.bytes(16)!.hex()
	content := line[..line.len - 1] + ssh_enrollment_generation + generation + '\n'
	dir := s.open_organization_ssh_dir(true)!
	defer { C.close(dir) }
	temporary := '.' + name + '.new'
	// Recover a temporary file left by a process that died holding the lock.
	if C.unlinkat(dir, temporary.str, 0) != 0 && C.errno != C.ENOENT {
		return error('cannot retire unfinished organization SSH enrollment')
	}
	fd := C.openat(dir, temporary.str, C.O_WRONLY | C.O_CREAT | C.O_EXCL | C.O_NOFOLLOW | C.O_CLOEXEC,
		0o600)
	if fd < 0 {
		return error('cannot create organization SSH enrollment')
	}
	defer {
		C.close(fd)
		C.unlinkat(dir, temporary.str, 0)
	}
	mut written := 0
	for written < content.len {
		n := C.write(fd, unsafe { content.str + written }, uint(content.len - written))
		if n < 0 && C.errno == C.EINTR {
			continue
		}
		if n <= 0 {
			return error('cannot write organization SSH enrollment')
		}
		written += int(n)
	}
	// OpenSSH reads authorized key files under the target account's credentials.
	if C.fchmod(fd, 0o644) != 0 || C.fsync(fd) != 0 {
		return error('cannot persist organization SSH enrollment')
	}
	if C.renameat(dir, temporary.str, dir, name.str) != 0 {
		return error('cannot publish organization SSH enrollment')
	}
	if C.fsync(dir) != 0 {
		return error('organization SSH enrollment was published but its directory could not be synced')
	}
}

pub fn (s Store) organization_ssh_identity(user User) !(bool, SshOrganizationIdentity) {
	enrolled, identity, _ := s.read_organization_ssh(user)!
	return enrolled, identity
}

pub fn (s Store) organization_ssh_snapshot(user User) !SshEnrollmentSnapshot {
	enrolled, identity, revision := s.read_organization_ssh(user)!
	if !enrolled {
		return error('account has no organization SSH enrollment')
	}
	return SshEnrollmentSnapshot{user.name, user.uid, identity.principal, identity.fingerprint, revision}
}

fn (s Store) read_organization_ssh(user User) !(bool, SshOrganizationIdentity, string) {
	name := ssh_identity_name(user)!
	dir := s.open_organization_ssh_dir(false)!
	if dir < 0 {
		return false, SshOrganizationIdentity{}, ''
	}
	defer { C.close(dir) }
	return s.read_organization_ssh_at(dir, name)
}

fn (s Store) read_organization_ssh_at(dir int, name string) !(bool, SshOrganizationIdentity, string) {
	fd := C.openat(dir, name.str, C.O_RDONLY | C.O_NONBLOCK | C.O_NOFOLLOW | C.O_CLOEXEC)
	if fd < 0 {
		if C.errno == C.ENOENT {
			return false, SshOrganizationIdentity{}, ''
		}
		return error('cannot open organization SSH enrollment')
	}
	defer { C.close(fd) }
	mut info := C.stat{}
	if C.fstat(fd, &info) != 0 || info.st_nlink != 1 || info.st_mode & 0o170777 != 0o100644
		|| (info.st_uid != 0 && (s.owned || info.st_uid != u32(C.geteuid()))) {
		return error('organization SSH enrollment must have a trusted owner and permissions')
	}
	content := read_ssh_ca_fd(fd)!
	identity := decode_organization_ssh(content)!
	// Include the file identity for legacy records written without a generation.
	revision := sha256.hexhash('${name}\n${u64(info.st_dev)} ${u64(info.st_ino)} ${info.st_ctime}\n${content}')
	return true, identity, revision
}

// The caller holds the shared account lock from database load through the
// complete read. Only current ordinary accounts can contribute rows.
pub fn (s Store) organization_ssh_inventory(db &Database, fingerprint string) !string {
	if !valid_ssh_authority_fingerprint(fingerprint) {
		return error('expected an OpenSSH SHA256 authority fingerprint')
	}
	dir := s.open_organization_ssh_dir(false)!
	if dir < 0 { return '' }
	defer { C.close(dir) }
	mut rows := []string{cap: max_ssh_reconciliation_batch}
	for user in db.users {
		if !is_person(user) { continue }
		name := ssh_identity_name(user)!
		enrolled, identity, revision := s.read_organization_ssh_at(dir, name) or {
			return error('${user.name}: ${err.msg()}')
		}
		if !enrolled || fingerprint != identity.fingerprint { continue }
		if !valid_ssh_directory_principal(identity.principal) {
			return error('enrollment for ${user.name} must have a directory mail principal')
		}
		if rows.len == max_ssh_reconciliation_batch {
			return error('authority inventory exceeds ${max_ssh_reconciliation_batch} enrollments; nominate a smaller batch')
		}
		rows << SshEnrollmentSnapshot{user.name, user.uid, identity.principal, identity.fingerprint,
			revision}.encode()
	}
	rows.sort()
	return rows.join('')
}

// Missing files are already revoked. Only the named entry in the pinned
// administrator directory can be removed.
pub fn (s Store) clear_organization_ssh(user User) ! {
	name := ssh_identity_name(user)!
	dir := s.open_organization_ssh_dir(false)!
	if dir < 0 {
		return
	}
	defer { C.close(dir) }
	if C.unlinkat(dir, name.str, 0) != 0 {
		if C.errno == C.ENOENT {
			return
		}
		return error('cannot revoke organization SSH enrollment')
	}
	if C.fsync(dir) != 0 {
		return error('organization SSH enrollment was revoked but its directory could not be synced')
	}
}

pub fn read_ssh_ca_fd(fd int) !string {
	mut data := [max_ssh_ca_input + 1]u8{}
	return read_ssh_public_fd(fd, mut data[..], 'SSH authority public key')
}

pub fn read_ssh_certificate_fd(fd int) !string {
	mut data := [max_ssh_certificate_input + 1]u8{}
	return read_ssh_public_fd(fd, mut data[..], 'SSH user certificate')
}

pub fn read_ssh_reconciliation_fd(fd int) !string {
	mut data := [2049]u8{}
	return read_ssh_public_fd(fd, mut data[..], 'SSH reconciliation input')
}

pub const max_ssh_reconciliation_batch = 16

pub fn read_ssh_reconciliation_batch_fd(fd int) !string {
	mut data := []u8{len: max_ssh_reconciliation_batch * 2048 + 65}
	return read_ssh_public_fd(fd, mut data, 'SSH reconciliation batch')
}

fn read_ssh_public_fd(fd int, mut data []u8, kind string) !string {
	mut length := 0
	for length < data.len {
		n := C.read(fd, unsafe { &data[length] }, uint(data.len - length))
		if n < 0 && C.errno == C.EINTR {
			continue
		}
		if n < 0 {
			return error('cannot read ${kind}')
		}
		if n == 0 {
			return unsafe { tos(&data[0], length) }.clone()
		}
		length += int(n)
	}
	return error('${kind} is too large')
}
