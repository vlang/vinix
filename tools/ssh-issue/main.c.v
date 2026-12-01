// SPDX-License-Identifier: GPL-2.0-or-later
module main

import accountcore
import os
import strconv
import time
import tools.packages.pkgcore
import tools.sourcecommand

#include <fcntl.h>
#include <sys/stat.h>
#include <unistd.h>

fn C.fstat(int, &C.stat) int

const usage = 'Usage\n  vinix-ssh-issue CA_PUBLIC CA_FINGERPRINT PRINCIPAL SERIAL MINUTES SUBJECT_PUBLIC NEW_CERTIFICATE\n'
const skew_seconds = 300
const max_minutes = 480

fn positive_number(text string, maximum u64, label string) !u64 {
	if text == '' || text.len > 20 || text.bytes().any(it < `0` || it > `9`) {
		return error('invalid ${label}')
	}
	number := strconv.parse_uint(text, 10, 64) or { return error('invalid ${label}') }
	if number == 0 || number > maximum { return error('invalid ${label}') }
	return number
}

fn read_public_file(path string, certificate bool) !string {
	fd := C.open(path.str, C.O_RDONLY | C.O_NONBLOCK | C.O_CLOEXEC | C.O_NOFOLLOW)
	if fd < 0 { return error('cannot open SSH public file: ${os.error_posix()}') }
	defer { C.close(fd) }
	mut info := C.stat{}
	if C.fstat(fd, unsafe { &info }) != 0 || info.st_mode & 0o170000 != 0o100000 {
		return error('SSH public files must be regular files')
	}
	return if certificate {
		accountcore.read_ssh_certificate_fd(fd)
	} else {
		accountcore.read_ssh_ca_fd(fd)
	}
}

fn certificate_time(seconds u64) string {
	return time.unix(i64(seconds)).format_ss().replace_each(['-', '', ' ', '', ':', '']) + 'Z'
}

fn issue(signer string, agent string, authority string, identity accountcore.SshOrganizationIdentity, request accountcore.SshCertificateIssuance) !string {
	work := sourcecommand.temporary('vinix-ssh-issue')!
	defer { os.rmdir_all(work) or {} }
	ca_path := os.abs_path(work + '/authority.pub')
	subject_path := os.abs_path(work + '/subject.pub')
	os.write_file(ca_path, authority + '\n')!
	os.write_file(subject_path, request.subject + '\n')!
	validity := '${certificate_time(request.valid_after)}:${certificate_time(request.valid_before)}'
	result := sourcecommand.capture([signer, '-q', '-U', '-s', ca_path, '-I', request.key_id, '-n',
		identity.principal, '-z', request.serial.str(), '-V', validity, '-O', 'clear', '-O',
		'permit-pty', subject_path], {
		'SSH_AUTH_SOCK': agent
		'LC_ALL':        'C'
	}, 30, 4096, unsafe { nil })!
	if result.status != 0 {
		return error('ssh-keygen could not sign with the pinned authority in SSH_AUTH_SOCK')
	}
	certificate := read_public_file(work + '/subject-cert.pub', true)!
	identity.check_issued_certificate(certificate, u64(time.utc().unix()), request)!
	return certificate.trim_right('\r\n') + '\n'
}

fn run(args []string) ! {
	if args.len == 0 || args == ['--help'] || args == ['help'] {
		print(usage)
		return
	}
	if args.len != 7 { return error(usage) }
	serial := positive_number(args[3], max_u64, 'certificate serial')!
	minutes := positive_number(args[4], max_minutes, 'validity in minutes (1 through 480)')!
	identity := accountcore.SshOrganizationIdentity{ principal: args[2], fingerprint: args[1] }
	authority := identity.pinned_authority(read_public_file(args[0], false)!)!
	subject, fingerprint := accountcore.ssh_ed25519_public_key(read_public_file(args[5], false)!)!
	if fingerprint == identity.fingerprint { return error('the subject must have its own key') }
	agent := os.getenv('SSH_AUTH_SOCK')
	if !os.is_abs_path(agent) {
		return error('select an SSH agent with an absolute SSH_AUTH_SOCK path')
	}
	signer := os.find_abs_path_of_executable('ssh-keygen')!
	now := time.utc().unix()
	if now < skew_seconds { return error('set the workstation clock before issuing certificates') }
	request := accountcore.SshCertificateIssuance{
		subject:      subject
		key_id:       'vinix:${identity.principal}:${serial}'
		serial:       serial
		valid_after:  u64(now - skew_seconds)
		valid_before: u64(now) + minutes * 60
	}
	pkgcore.atomic_write_new_after(args[6], fn [signer, agent, authority, identity, request] () !string {
		return issue(signer, agent, authority, identity, request)
	})!
	println('serial=${serial}\tvalid-after=${request.valid_after}\tvalid-before=${request.valid_before}')
}

fn main() {
	run(os.args[1..]) or {
		eprintln('vinix-ssh-issue: ${err}')
		exit(1)
	}
}
