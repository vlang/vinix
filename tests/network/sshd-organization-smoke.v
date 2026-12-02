// SPDX-License-Identifier: GPL-2.0-or-later
// Run as init with the OpenSSH and native account tools installed.
import os

fn C.usleep(u32) int
fn C.pause() int
fn C.dup2(int, int) int

fn checked(command []string) !string {
	result := os.exec(command)
	if result.exit_code != 0 {
		return error('${command}: ${result.output}')
	}
	return result.output
}

fn account_input(arguments []string, input_file string) os.Result {
	mut command := os.new_process('/usr/sbin/vinix-account')
	defer { command.close() }
	command.set_args(arguments)
	command.set_redirect_stdio_merged()
	command.set_stdin_path(input_file)
	command.run()
	output := command.stdout_slurp()
	command.wait()
	return os.Result{ exit_code: command.code, output: output }
}

fn account_with_input(arguments []string, input_file string) !string {
	result := account_input(arguments, input_file)
	if result.exit_code != 0 {
		return error('vinix-account ${arguments[0]}: ${result.output}')
	}
	return result.output
}

fn organization_certificate(work string, name string, authority string, principal string, validity string) !string {
	key := work + '/' + name
	checked(['/usr/bin/ssh-keygen', '-q', '-t', 'ed25519', '-N', '', '-f', key])!
	checked(['/usr/bin/ssh-keygen', '-q', '-s', authority, '-I', name, '-n', principal, '-V', validity,
		key + '.pub'])!
	return key
}

fn organization_denied(options []string, identity string, label string) ! {
	denied := os.exec(['/usr/bin/ssh', ...options, '-i', identity, 'org-test@127.0.0.1', '/bin/true'])
	if denied.exit_code != 255 || !denied.output.contains('Permission denied') {
		return error('${label}: ${denied.output}')
	}
}

fn enrollment_snapshot(status string) !string {
	snapshot := checked(['/usr/sbin/vinix-account', 'ssh-snapshot', 'org-test'])!
	prefix := 'vinix-ssh-enrollment\t1\t${status.trim_space()}\t'
	if !snapshot.starts_with(prefix) || !snapshot.ends_with('\n') || snapshot.len != prefix.len + 65 {
		return error('the snapshot omitted the installed SSH account, authority or revision')
	}
	return snapshot
}

fn organization_snapshot_batch(authority string, pin string, status string, options []string,
	identity string) ! {
	account := '/usr/sbin/vinix-account'
	account_with_input(['add', 'org-second'], '/dev/null')!
	incomplete := os.exec([account, 'ssh-snapshot-batch', 'org-test', 'org-second'])
	if incomplete.exit_code != 1 || !incomplete.output.contains('org-second: account has no organization SSH enrollment')
		|| incomplete.output.contains('vinix-ssh-enrollment\t') {
		return error('the installed account tool emitted a partial enrollment batch')
	}
	account_with_input(['ssh-enroll', 'org-second', 'second@example.org', pin], authority)!
	second := checked([account, 'ssh-snapshot', 'org-second'])!
	batch := checked([account, 'ssh-snapshot-batch', 'org-second', 'org-test'])!
	if batch != second + enrollment_snapshot(status)! {
		return error('the installed account tool changed the snapshot format, order or identity')
	}
	ordinary := os.exec(['/usr/bin/ssh', ...options, '-i', identity, 'org-test@127.0.0.1',
		'/usr/sbin/vinix-account ssh-snapshot-batch org-second org-test'])
	if ordinary.exit_code != 1 || !ordinary.output.contains('only root may')
		|| ordinary.output.contains('vinix-ssh-enrollment\t') {
		return error('an ordinary SSH login bypassed the batch snapshot privilege boundary')
	}
	inventory := checked([account, 'ssh-snapshot-inventory', pin])!
	if inventory != batch {
		return error('the installed command did not discover both enrollments in account order')
	}
	denied := os.exec(['/usr/bin/ssh', ...options, '-i', identity, 'org-test@127.0.0.1',
		'/usr/sbin/vinix-account ssh-snapshot-inventory ${pin}'])
	if denied.exit_code != 1 || !denied.output.contains('only root may')
		|| denied.output.contains('vinix-ssh-enrollment\t') {
		return error('an ordinary SSH login bypassed the authority inventory privilege boundary')
	}
	println('VINIX HOST SSH AUTHORITY INVENTORY: PASS')
	println('VINIX HOST SSH BATCH SNAPSHOT: PASS')
}

fn reviewed_revocation(work string, options []string, identity string, enrollment []string, authority string, status string) ! {
	account := '/usr/sbin/vinix-account'
	personal := work + '/personal'
	home := '/home/org-test'
	keys := home + '/.ssh/authorized_keys'
	marker := home + '/personal-file'
	checked(['/usr/bin/ssh-keygen', '-q', '-t', 'ed25519', '-N', '', '-f', personal])!
	os.mkdir(home + '/.ssh', mode: 0o700)!
	personal_key := os.read_file(personal + '.pub')!
	os.write_file(keys, personal_key)!
	os.chmod(keys, 0o600)!
	os.write_file(marker, 'personal data\n')!
	checked(['/bin/busybox', 'chown', '-R', 'org-test:org-test', home + '/.ssh', marker])!
	login := ['/usr/bin/ssh', ...options, '-i', personal, 'org-test@127.0.0.1',
		'/bin/busybox cat personal-file']
	if checked(login)!.trim_space().all_after_last('\n') != 'personal data' {
		return error('the independent SSH key did not reach the local account')
	}
	mut local_files := map[string]string{}
	for path in ['/etc/passwd', '/etc/group', '/etc/shadow'] {
		local_files[path] = os.read_file(path)!
	}
	// The workstation fixture qualifies the live directory report. Here the
	// report carries the actual installed account tool's host-local snapshot.
	report := work + '/directory-absence.tsv'
	review := 'vinix-ssh-reconciliation\t1\nserver\tdirectory.example.test:636\ntrust-sha256\t${'0'.repeat(64)}\nbase\tdc=example,dc=test\nresult\tabsent\ndirectory-principal\t-\n'
	first := enrollment_snapshot(status)!
	os.write_file(report, review + first)!
	account_with_input(enrollment, authority)!
	current := enrollment_snapshot(status)!
	refused := account_input(['ssh-revoke-reviewed', 'org-test'], report)
	if current == first || refused.exit_code != 1 || !refused.output.contains('differs from the current account enrollment')
		|| enrollment_snapshot(status)! != current {
		return error('a stale absence report affected an identical restaged enrollment')
	}
	checked(['/usr/bin/ssh', ...options, '-i', identity, 'org-test@127.0.0.1', '/bin/true'])!
	os.write_file(report, review + current)!
	account_with_input(['ssh-revoke-reviewed', 'org-test'], report)!
	if account_input(['ssh-revoke-reviewed', 'org-test'], report).exit_code != 1 {
		return error('the account tool allowed replay of a completed revocation')
	}
	organization_denied(options, identity, 'certificate accepted after reviewed revocation')!
	if checked(login)!.trim_space().all_after_last('\n') != 'personal data'
		|| os.read_file(keys)! != personal_key {
		return error('reviewed revocation changed the independent SSH key or home data')
	}
	for path, before in local_files {
		if os.read_file(path)! != before {
			return error('reviewed revocation changed ${path}')
		}
	}
	println('VINIX REVIEWED SSH RECONCILIATION: PASS')
}

fn workstation_certificate_smoke(options []string, principal string) ! {
	work := '/root/workstation-issuer'
	if !os.is_dir(work) { return }
	authority := work + '/authority.pub'
	fields := checked(['/usr/bin/ssh-keygen', '-lf', authority])!.fields()
	if fields.len < 2 || !fields[1].starts_with('SHA256:') {
		return error('workstation issuer fixture CA fingerprint is missing')
	}
	account_with_input(['ssh-enroll', 'org-test', principal, fields[1]], authority)!
	for index, name in ['initial', 'renewed'] {
		serial := 51 + index
		certificate := work + '/' + name + '.pub'
		preflight := account_with_input(['ssh-check-certificate', 'org-test'], certificate)!
		if !preflight.contains('\tserial=${serial}\tvalid-after=') || !preflight.ends_with('\tcritical-options=false\n') {
			return error('workstation issuer certificate failed the expected preflight')
		}
		login := [...options, '-i', work + '/subject', '-o', 'CertificateFile=${certificate}']
		result := checked(['/usr/bin/ssh', ...login, 'org-test@127.0.0.1', '/bin/busybox id -un'])!
		if result.trim_space().all_after_last('\n') != 'org-test' {
			return error('workstation issuer certificate received the wrong local account')
		}
		checked(['/usr/bin/ssh', ...login, '-n', '-tt', 'org-test@127.0.0.1', 'test -t 0'])!
		denied := os.exec(['/usr/bin/ssh', ...login, '-o', 'ExitOnForwardFailure=yes', '-R',
			'127.0.0.1:0:127.0.0.1:2222', 'org-test@127.0.0.1', '/bin/true'])
		if denied.exit_code != 255 || !denied.output.contains('remote port forwarding failed') {
			return error('workstation issuer certificate permitted SSH forwarding: ${denied.output}')
		}
	}
	checked(['/usr/sbin/vinix-account', 'ssh-revoke', 'org-test'])!
	println('VINIX WORKSTATION SSH ISSUER: PASS')
}

fn organization_smoke(work string, common []string) ! {
	account := '/usr/sbin/vinix-account'
	checked([account, 'init'])!
	account_with_input(['add', 'org-test'], '/dev/null')!
	authority := '${work}/organization-ca'
	other_ca := '${work}/wrong-ca'
	for ca in [authority, other_ca] {
		checked(['/usr/bin/ssh-keygen', '-q', '-t', 'ed25519', '-N', '', '-f', ca])!
	}
	principal := 'org-user@example.org'
	identity := organization_certificate(work, 'user', authority, principal, '-5m:+1h')!
	unmapped := organization_certificate(work, 'wrong-principal', authority, 'other@example.org',
		'-5m:+1h')!
	wrong_ca := organization_certificate(work, 'untrusted', other_ca, principal, '-5m:+1h')!
	expired := organization_certificate(work, 'expired', authority, principal, '-2h:-1h')!
	ca_report := checked(['/usr/bin/ssh-keygen', '-lf', authority + '.pub'])!.fields()
	if ca_report.len < 2 || !ca_report[1].starts_with('SHA256:') {
		return error('fixture CA fingerprint is missing')
	}
	enrollment := ['ssh-enroll', 'org-test', principal, ca_report[1]]
	options := [...common, '-o', 'BatchMode=yes', '-p', '2224']
	mut daemon := os.new_process('/usr/sbin/sshd')
	// All the rejection cases use one loopback address. Keep the daemon's
	// source penalty from masking later credential checks.
	daemon.set_args(['-D', '-4', '-p', '2224', '-o', 'ListenAddress=127.0.0.1', '-o',
		'PidFile=${work}/organization-sshd.pid', '-o', 'PerSourcePenalties=no'])
	daemon.run()
	defer {
		daemon.signal_term()
		daemon.wait()
		daemon.close()
	}
	login := ['/usr/bin/ssh', ...options, '-i', identity, 'org-test@127.0.0.1', '/bin/busybox id -un']
	mut result := os.Result{}
	for _ in 0 .. 30 {
		result = os.exec(login)
		if !result.output.contains('Connection refused') || !daemon.is_alive() {
			break
		}
		C.usleep(100_000)
	}
	if result.exit_code != 255 || !result.output.contains('Permission denied') {
		return error('certificate accepted before enrollment or listener unavailable: ${result.output}')
	}
	account_with_input(enrollment, authority + '.pub')!
	status := checked([account, 'ssh-status', 'org-test'])!
	if !status.contains(principal + '\t' + ca_report[1]) {
		return error('enrollment status did not report the pinned CA and principal')
	}
	preflight := ['ssh-check-certificate', 'org-test']
	checked_certificate := account_with_input(preflight, identity + '-cert.pub')!
	if !checked_certificate.starts_with(status.trim_space() + '\tserial=0\tvalid-after=')
		|| !checked_certificate.ends_with('\tcritical-options=false\n') {
		return error('certificate preflight omitted enrollment or validity fields')
	}
	for key, reason in {
		unmapped: 'does not name the enrolled principal'
		wrong_ca: 'authority does not match'
		expired:  'has expired'
	} {
		refused := account_input(preflight, key + '-cert.pub')
		if refused.exit_code != 1 || !refused.output.contains(reason) {
			return error('unexpected certificate preflight result: ${refused.output}')
		}
	}
	result = os.exec(login)
	if result.exit_code != 0 || result.output.trim_space().all_after_last('\n') != 'org-test' {
		return error('certificate did not receive its local account: ${result.output}')
	}
	// The CA certificate must permit an ordinary terminal but cannot enable
	// SSH forwarding even when the issuer's certificate requests it.
	checked(['/usr/bin/ssh', ...options, '-n', '-tt', '-i', identity, 'org-test@127.0.0.1', 'test -t 0'])!
	result = os.exec(['/usr/bin/ssh', ...options, '-o', 'ExitOnForwardFailure=yes', '-R',
		'127.0.0.1:0:127.0.0.1:2222', '-i', identity, 'org-test@127.0.0.1', '/bin/true'])
	if result.exit_code != 255 || !result.output.contains('remote port forwarding failed') {
		return error('certificate permitted SSH forwarding: ${result.output}')
	}
	organization_denied(options, unmapped, 'unmapped principal accepted')!
	organization_denied(options, wrong_ca, 'wrong certificate authority accepted')!
	organization_denied(options, expired, 'expired certificate accepted')!
	checked([account, 'lock', 'org-test', 'on'])!
	locked := os.exec(login)
	if locked.exit_code != 255 || (!locked.output.contains('Permission denied')
		&& !locked.output.contains('Connection closed by 127.0.0.1 port 2224')) {
		return error('unexpected certificate result for a locked account: ${locked.output}')
	}
	checked([account, 'lock', 'org-test', 'off'])!
	checked(login)!
	checked([account, 'ssh-revoke', 'org-test'])!
	preflight_revoked := account_input(preflight, identity + '-cert.pub')
	if preflight_revoked.exit_code != 1 || !preflight_revoked.output.contains('no organization SSH enrollment') {
		return error('certificate preflight accepted a revoked enrollment')
	}
	organization_denied(options, identity, 'certificate for a revoked enrollment accepted')!
	account_with_input(enrollment, authority + '.pub')!
	organization_snapshot_batch(authority + '.pub', ca_report[1], status, options, identity)!
	reviewed_revocation(work, options, identity, enrollment, authority + '.pub', status)!
	account_with_input(enrollment, authority + '.pub')!
	checked([account, 'remove', '--remove-home', 'org-test'])!
	account_with_input(['add', 'org-test'], '/dev/null')!
	recreated := checked([account, 'ssh-status', 'org-test'])!
	if recreated.fields().len < 2 || recreated.fields()[1] != status.fields()[1] {
		return error('fixture did not reuse the removed account ID')
	}
	organization_denied(options, identity, 'replacement account inherited an SSH certificate mapping')!
	workstation_certificate_smoke(options, principal)!
}

fn smoke() ! {
	work := checked(['/bin/busybox', 'mktemp', '-d', '/root/vinix-org-ssh.XXXXXX'])!.trim_space()
	defer { os.rmdir_all(work) or {} }
	checked(['/usr/bin/ssh-keygen', '-A'])!
	checked(['/usr/sbin/sshd', '-t'])!
	config := checked(['/usr/sbin/sshd', '-T'])!.split_into_lines()
	for setting in ['usepam yes', 'pamservicename vinix-sshd',
		'authorizedkeysfile .ssh/authorized_keys /etc/ssh/vinix-organization/%U-%u'] {
		if setting !in config {
			return error('missing effective sshd setting: ${setting}')
		}
	}
	common := ['-F', '/dev/null', '-o', 'ConnectTimeout=3', '-o', 'StrictHostKeyChecking=accept-new',
		'-o', 'UserKnownHostsFile=${work}/known_hosts', '-o', 'IdentitiesOnly=yes']
	organization_smoke(work, common)!
}

fn main() {
	$if amd64 {
		if os.getpid() == 1 {
			fd := C.open(c'/dev/com1', C.O_WRONLY)
			if fd >= 0 {
				C.dup2(fd, 1)
				C.dup2(fd, 2)
				C.close(fd)
			}
		}
	}
	os.setenv('PATH', '/bin:/sbin:/usr/bin:/usr/sbin', true)
	mut status := 0
	smoke() or {
		eprintln('VINIX ORGANIZATION SSH: FAIL: ${err}')
		status = 1
	}
	if status == 0 { println('VINIX ORGANIZATION SSH: PASS') }
	flush_stdout()
	if os.getpid() != 1 {
		exit(status)
	}
	for {
		C.pause()
	}
}
