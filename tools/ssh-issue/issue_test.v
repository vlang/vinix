// SPDX-License-Identifier: GPL-2.0-or-later
module main

import accountcore
import os
import time
import tools.sourcecommand

fn issuer_fixture_command(args []string, environment map[string]string) !string {
	result := sourcecommand.capture(args, environment, 90, 64 * 1024, unsafe { nil })!
	if result.status != 0 {
		return error('${args[0]} failed (${result.status}): ${result.stderr}')
	}
	return result.stdout
}

fn issuer_account(binary string, root string, args []string, input string) os.Result {
	mut child := os.new_process(binary)
	defer { child.close() }
	child.set_args(['--root', root, ...args])
	child.set_stdin_path(input)
	child.set_redirect_stdio_merged()
	child.run()
	output := child.stdout_slurp()
	child.wait()
	return os.Result{ exit_code: child.code, output: output }
}

fn test_issuer_interoperates_with_openssh_and_vinix_account_rotation() ! {
	work := sourcecommand.temporary('v-ssh-issue-test')!
	defer { os.rmdir_all(work) or {} }
	repo := os.dir(os.dir(os.dir(@FILE)))
	lookup := '@vlib|@vmodules|${repo}|${repo}/tools/accounts'
	mut environment := os.environ()
	issuer := work + '/vinix-ssh-issue'
	account := work + '/vinix-account'
	issuer_fixture_command([@VEXE, '-cc', @CCOMPILER, '-path', lookup, '-o', issuer, os.dir(@FILE)], environment)!
	issuer_fixture_command([@VEXE, '-cc', @CCOMPILER, '-enable-globals', '-path', lookup, '-o',
		account, repo + '/tools/accounts/account.v'], environment)!
	keygen := os.find_abs_path_of_executable('ssh-keygen')!
	for name in ['ca', 'replacement', 'subject'] {
		issuer_fixture_command([keygen, '-q', '-t', 'ed25519', '-N', '', '-f', work + '/' + name], environment)!
	}
	ca := work + '/ca.pub'
	replacement := work + '/replacement.pub'
	subject := work + '/subject.pub'
	_, pin := accountcore.ssh_ed25519_public_key(os.read_file(ca)!)!
	_, replacement_pin := accountcore.ssh_ed25519_public_key(os.read_file(replacement)!)!
	socket := work + '/agent.sock'
	mut agent := os.new_process(os.find_abs_path_of_executable('ssh-agent')!)
	defer {
		agent.signal_term()
		agent.wait()
		agent.close()
	}
	agent.set_args(['-D', '-a', socket])
	agent.set_redirect_stdio_merged()
	agent.run()
	for _ in 0 .. 30 {
		if os.exists(socket) || !agent.is_alive() { break }
		time.sleep(100 * time.millisecond)
	}
	environment['SSH_AUTH_SOCK'] = socket
	add := os.find_abs_path_of_executable('ssh-add')!
	issuer_fixture_command([add, work + '/ca'], environment)!
	principal := 'alice@example.org'
	first := work + '/initial-cert.pub'
	renewal := work + '/renewed-cert.pub'
	rotated := work + '/rotated-cert.pub'
	for rejected in [
		[issuer, ca, replacement_pin, principal, '1', '60', subject, first],
		[issuer, ca, pin, principal + ',admin', '1', '60', subject, first],
		[issuer, ca, pin, principal, '0', '60', subject, first],
		[issuer, ca, pin, principal, '18446744073709551616', '60', subject, first],
		[issuer, ca, pin, principal, '1', '481', subject, first],
		[issuer, ca, pin, principal, '1', '60', ca, first],
		[issuer, replacement, replacement_pin, principal, '1', '60', subject, first],
	] {
		result := sourcecommand.capture(rejected, environment, 30, 4096, unsafe { nil })!
		assert result.status != 0 && !os.exists(first)
	}
	issued := [issuer, ca, pin, principal, '41', '60', subject, first]
	issuer_fixture_command(issued, environment)!
	before := os.read_file(first)!
	refused := sourcecommand.capture(issued, environment, 30, 4096, unsafe { nil })!
	assert refused.status != 0 && refused.stderr.contains('already exists')
	assert os.read_file(first)! == before
	issuer_fixture_command([issuer, ca, pin, principal, '42', '480', subject, renewal], environment)!
	identity := accountcore.SshOrganizationIdentity{ principal: principal, fingerprint: pin }
	now := u64(time.utc().unix())
	initial := identity.check_certificate(before, now)!
	refreshed := identity.check_certificate(os.read_file(renewal)!, now)!
	assert initial.serial == 41 && initial.valid_before - initial.valid_after == 3900
	assert refreshed.serial == 42 && refreshed.valid_before - refreshed.valid_after == 29100
	listing := issuer_fixture_command([keygen, '-L', '-f', renewal], environment)!
	assert listing.all_after('Extensions:').trim_space() == 'permit-pty'
	assert listing.contains('vinix:${principal}:42')
	assert !refreshed.critical_options

	root := work + '/root'
	os.mkdir_all(root + '/etc/ssh', mode: 0o755)!
	os.write_file(root + '/etc/passwd', 'root:x:0:0:root:/root:/bin/sh\nalice:x:1000:1000:Alice:/home/alice:/bin/sh\n')!
	os.write_file(root + '/etc/group', 'root:x:0:\nalice:x:1000:\n')!
	check := ['ssh-check-certificate', 'alice']
	assert issuer_account(account, root, ['ssh-enroll', 'alice', principal, pin], ca).exit_code == 0
	assert issuer_account(account, root, check, first).output.contains('serial=41\t')
	assert issuer_account(account, root, check, renewal).output.contains('serial=42\t')
	issuer_fixture_command([add, work + '/replacement'], environment)!
	issuer_fixture_command([issuer, replacement, replacement_pin, principal, '43', '60', subject,
		rotated], environment)!
	assert issuer_account(account, root, check, rotated).exit_code == 1
	assert issuer_account(account, root, ['ssh-enroll', 'alice', principal, replacement_pin], replacement).exit_code == 0
	assert issuer_account(account, root, check, renewal).exit_code == 1
	final_check := issuer_account(account, root, check, rotated)
	assert final_check.exit_code == 0 && final_check.output.contains('serial=43\t')
}
