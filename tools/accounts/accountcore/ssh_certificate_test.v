// SPDX-License-Identifier: GPL-2.0-or-later
module accountcore

import encoding.base64
import io.util
import os
import time

fn run_certificate_keygen(arguments []string) ! {
	result := os.exec(['ssh-keygen', ...arguments])
	if result.exit_code != 0 { return error('fixture ssh-keygen failed: ${result.output}') }
}

fn issue_certificate(ca string, key string, options []string) !string {
	run_certificate_keygen(['-q', '-s', ca, '-I', 'fixture-renewal', '-z', '42', ...options,
		key + '.pub'])!
	return os.read_file(key + '-cert.pub')
}

fn expect_certificate_error(identity SshOrganizationIdentity, key string, at u64, diagnostic string) {
	identity.check_certificate(key, at) or {
		assert err.msg().contains(diagnostic)
		return
	}
	assert false, 'accepted certificate expected to fail with ${diagnostic}'
}

fn certificate_account_command(binary string, root string, args []string, input string) os.Result {
	mut command := os.new_process(binary)
	defer { command.close() }
	command.set_args(['--root', root, ...args])
	command.set_redirect_stdio_merged()
	command.set_stdin_path(input)
	command.run()
	output := command.stdout_slurp()
	command.wait()
	return os.Result{ exit_code: command.code, output: output }
}

fn check_certificate_cli(work string, authority string, certificate string, fingerprint string) ! {
	accounts := os.dir(os.dir(@FILE))
	repository := os.dir(os.dir(accounts))
	binary := work + '/vinix-account'
	build := os.exec([@VEXE, '-nocache', '-cc', @CCOMPILER, '-enable-globals', '-gc', 'none',
		'-manualfree', '-path', '@vlib|@vmodules|${repository}|${accounts}', '-o', binary,
		accounts + '/account.v'])
	if build.exit_code != 0 {
		return error('could not build fixture account command: ${build.output}')
	}
	root := work + '/image'
	os.mkdir_all(root + '/etc/ssh', mode: 0o755)!
	os.write_file(root + '/etc/passwd', 'root:x:0:0:root:/root:/bin/sh\nalice:x:1000:1000:Alice:/home/alice:/bin/sh\n')!
	os.write_file(root + '/etc/group', 'root:x:0:\nalice:x:1000:\n')!
	check := ['ssh-check-certificate', 'alice']
	unmanaged := certificate_account_command(binary, root, check, certificate)
	assert unmanaged.exit_code == 1 && unmanaged.output.contains('no organization SSH enrollment')
	enrolled := certificate_account_command(binary, root, ['ssh-enroll', 'alice', 'alice@example.org',
		fingerprint], authority)
	assert enrolled.exit_code == 0, enrolled.output
	checked := certificate_account_command(binary, root, check, certificate)
	assert checked.exit_code == 0, checked.output
	assert checked.output.starts_with('alice\t1000\talice@example.org\t${fingerprint}\tserial=42\tvalid-after=')
	assert checked.output.ends_with('\tcritical-options=true\n')
	revoked := certificate_account_command(binary, root, ['ssh-revoke', 'alice'], '/dev/null')
	assert revoked.exit_code == 0, revoked.output
	after_revocation := certificate_account_command(binary, root, check, certificate)
	assert after_revocation.exit_code == 1 && after_revocation.output.contains('no organization SSH enrollment')
}

fn test_organization_certificate_check_uses_ssh_keygen_wire_format() ! {
	work := util.temp_dir(path: os.real_path(os.temp_dir()), pattern: 'vinix-ssh-cert-*')!
	defer { os.rmdir_all(work) or {} }
	ca := work + '/ca'
	other_ca := work + '/other-ca'
	key := work + '/key'
	for path in [ca, other_ca, key] {
		run_certificate_keygen(['-q', '-t', 'ed25519', '-N', '', '-f', path])!
	}
	_, fingerprint := ssh_ed25519_public_key(os.read_file(ca + '.pub')!)!
	identity := SshOrganizationIdentity{
		principal:   'alice@example.org'
		fingerprint: fingerprint
	}
	options := ['-n', 'other@example.org,alice@example.org', '-V', '-5m:+1h', '-O',
		'source-address=127.0.0.1']
	certificate := issue_certificate(ca, key, options)!
	now := u64(time.utc().unix())
	valid := identity.check_certificate(certificate, now)!
	assert valid.serial == 42
	assert valid.valid_after < now && now < valid.valid_before
	assert valid.critical_options
	assert identity.check_certificate(certificate, valid.valid_after)! == valid
	expect_certificate_error(identity, certificate, valid.valid_after - 1, 'not yet valid')
	expect_certificate_error(identity, certificate, valid.valid_before, 'expired')
	check_certificate_cli(work, ca + '.pub', key + '-cert.pub', fingerprint)!
	loose := issue_certificate(ca, key, ['-n', identity.principal, '-V', '-5m:+1h', '-O', 'clear',
		'-O', 'permit-pty', '-O', 'permit-agent-forwarding'])!
	loose_validity := identity.check_certificate(loose, now)!
	mut wrong_policy := false
	identity.check_issued_certificate(loose, now, SshCertificateIssuance{
		subject:      os.read_file(key + '.pub')!
		key_id:       'fixture-renewal'
		serial:       loose_validity.serial
		valid_after:  loose_validity.valid_after
		valid_before: loose_validity.valid_before
	}) or {
		wrong_policy = err.msg().contains('unexpected extensions')
		SshCertificateValidity{}
	}
	assert wrong_policy
	incorrect := issue_certificate(other_ca, key, options)!
	expect_certificate_error(identity, incorrect, now, 'authority does not match')
	incorrect_principal := issue_certificate(ca, key, ['-n', 'Alice@example.org', '-V', '-5m:+1h'])!
	expect_certificate_error(identity, incorrect_principal, now, 'does not name the enrolled principal')
	any_principal := issue_certificate(ca, key, ['-V', '-5m:+1h'])!
	expect_certificate_error(identity, any_principal, now, 'does not name the enrolled principal')
	host := issue_certificate(ca, key, ['-h', '-n', identity.principal, '-V', '-5m:+1h'])!
	expect_certificate_error(identity, host, now, 'expected a user certificate')
	forever := issue_certificate(ca, key, ['-n', identity.principal])!
	expect_certificate_error(identity, forever, now, 'finite validity interval')
	fields := certificate.fields()
	mut tampered := base64.decode(fields[1])
	// Alter the signed nonce while keeping the key, principal and dates intact.
	tampered[8 + ssh_user_certificate_algorithm.len] ^= 1
	expect_certificate_error(identity, fields[0] + ' ' + base64.encode(tampered), now,
		'invalid SSH certificate signature')
	expect_certificate_error(identity, fields[0] + ' ' + base64.encode(tampered[..16]), now,
		'truncated SSH certificate')
	expect_certificate_error(identity, certificate + certificate, now, 'expected one OpenSSH certificate line')
	expect_certificate_error(identity, certificate + 'x'.repeat(max_ssh_certificate_input), now,
		'certificate is too large')
}
