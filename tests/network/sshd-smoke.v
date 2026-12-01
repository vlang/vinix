// SPDX-License-Identifier: GPL-2.0-or-later
// Run as init in a disposable Vinix guest with the OpenSSH layer installed.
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

fn password_attempt(options []string, password string) os.Result {
	os.setenv('VINIX_SSH_TEST_PASSWORD', password, true)
	defer { os.unsetenv('VINIX_SSH_TEST_PASSWORD') }
	return os.exec(['/usr/bin/ssh', ...options, '-p', '2223',
		'-o', 'PreferredAuthentications=password',
		'-o', 'NumberOfPasswordPrompts=1', 'ssh-test@127.0.0.1', '/bin/busybox id -un'])
}

fn password_smoke(work string, identity string, options []string) ! {
	checked(['/usr/sbin/vinix-account', 'init'])!
	password := 'ssh smoke fixture password'
	mut create := os.new_process('/usr/sbin/vinix-account')
	create.set_args(['add', 'ssh-test'])
	create.set_redirect_stdio_merged()
	create.run()
	create.stdin_write(password + '\n')
	output := create.stdout_slurp()
	create.wait()
	status := create.code
	create.close()
	if status != 0 {
		return error('unable to create a Vinix account: ${output}')
	}
	home_keys := '/home/ssh-test/.ssh'
	os.mkdir(home_keys, mode: 0o700)!
	os.cp(identity + '.pub', home_keys + '/authorized_keys')!
	checked(['/bin/busybox', 'chown', '-R', 'ssh-test:ssh-test', home_keys])!

	os.setenv('SSH_ASKPASS', os.abs_path(os.args[0]), true)
	os.setenv('SSH_ASKPASS_REQUIRE', 'force', true)
	mut daemon := os.new_process('/usr/sbin/sshd')
	daemon.set_args(['-D', '-e', '-4', '-p', '2223', '-o', 'ListenAddress=127.0.0.1',
		'-o', 'PidFile=${work}/password-sshd.pid', '-o', 'PasswordAuthentication=yes'])
	daemon.run()
	defer {
		daemon.signal_term()
		daemon.wait()
		daemon.close()
	}
	// Establish that the account's key works on this listener. Password
	// verification must fail closed until the native service is available.
	key_login := ['/usr/bin/ssh', ...options, '-o', 'BatchMode=yes', '-i', identity, '-p', '2223',
		'ssh-test@127.0.0.1', '/bin/busybox id -un']
	mut result := os.Result{}
	for _ in 0 .. 30 {
		result = os.exec(key_login)
		if !result.output.contains('Connection refused') || !daemon.is_alive() {
			break
		}
		C.usleep(100_000)
	}
	if result.exit_code != 0 || result.output.trim_space().all_after_last('\n') != 'ssh-test' {
		return error('ordinary account key login failed: ${result.output}')
	}
	result = password_attempt(options, password)
	if result.exit_code == 0 || !result.output.contains('Permission denied') {
		return error('unexpected login result without vinix-authd: ${result.output}')
	}

	mut authd := os.new_process('/usr/sbin/vinix-authd')
	authd.run()
	defer {
		authd.signal_term()
		authd.wait()
		authd.close()
	}
	for _ in 0 .. 30 {
		if os.exists('/run/vinix/auth.sock') || !authd.is_alive() { break }
		C.usleep(100_000)
	}
	result = password_attempt(options, 'incorrect fixture password')
	if result.exit_code == 0 || !result.output.contains('Permission denied') {
		return error('unexpected result for a wrong password: ${result.output}')
	}
	result = password_attempt(options, password)
	if result.exit_code != 0 || result.output.trim_space().all_after_last('\n') != 'ssh-test' {
		return error('Vinix account password login failed: ${result.output}')
	}
	checked(['/usr/sbin/vinix-account', 'lock', 'ssh-test', 'on'])!
	result = os.exec(key_login)
	if result.exit_code != 255 || (!result.output.contains('Permission denied')
		&& !result.output.contains('Connection closed')) {
		return error('unexpected public-key result for a locked account: ${result.output}')
	}
	result = password_attempt(options, password)
	if result.exit_code != 255 || !result.output.contains('Permission denied') {
		return error('unexpected password result for a locked account: ${result.output}')
	}
}

fn smoke() ! {
	work := checked(['/bin/busybox', 'mktemp', '-d', '/root/vinix-sshd.XXXXXX'])!.trim_space()
	defer { os.rmdir_all(work) or {} }
	identity := '${work}/identity'
	checked(['/usr/bin/ssh-keygen', '-q', '-t', 'ed25519', '-N', '', '-f', identity])!
	checked(['/usr/bin/ssh-keygen', '-A'])!
	checked(['/usr/sbin/sshd', '-t'])!
	config := checked(['/usr/sbin/sshd', '-T'])!.split_into_lines()
	for setting in ['usepam yes', 'pamservicename vinix-sshd',
		'passwordauthentication no', 'kbdinteractiveauthentication no',
		'permitrootlogin without-password'] {
		if setting !in config {
			return error('missing effective sshd setting: ${setting}')
		}
	}
	mut daemon := os.new_process('/usr/sbin/sshd')
	daemon.set_args(['-D', '-e', '-4', '-p', '2222', '-o', 'ListenAddress=127.0.0.1', '-o',
		'PidFile=${work}/sshd.pid', '-o', 'AuthorizedKeysFile=${identity}.pub'])
	daemon.run()
	defer {
		daemon.signal_term()
		daemon.wait()
		daemon.close()
	}
	common := ['-F', '/dev/null', '-o', 'ConnectTimeout=3', '-o',
		'StrictHostKeyChecking=accept-new', '-o', 'UserKnownHostsFile=${work}/known_hosts', '-o',
		'IdentitiesOnly=yes']
	options := [...common, '-o', 'BatchMode=yes']
	mut login := os.Result{}
	for _ in 0 .. 30 {
		login = os.exec(['/usr/bin/ssh', ...options, '-i', identity, '-p', '2222', 'root@127.0.0.1',
			'/bin/busybox id -u'])
		if !login.output.contains('connect to host 127.0.0.1 port 2222:') || !daemon.is_alive() {
			break
		}
		C.usleep(100_000)
	}
	if login.exit_code != 0 || login.output.trim_space().all_after_last('\n') != '0' {
		return error('SSH command failed: ${login.output}')
	}
	denied := os.exec(['/usr/bin/ssh', ...options, '-o', 'PubkeyAuthentication=no', '-p', '2222',
		'root@127.0.0.1', '/bin/true'])
	if denied.exit_code == 0 || !denied.output.contains('Permission denied (publickey)') {
		return error('SSH did not require a public key: ${denied.output}')
	}
	checked(['/usr/bin/ssh', ...options, '-n', '-tt', '-i', identity, '-p', '2222', 'root@127.0.0.1',
		'test -t 0'])!
	checked(['/usr/bin/scp', ...options, '-i', identity, '-P', '2222', '${identity}.pub',
		'root@127.0.0.1:${work}/copy'])!
	if os.read_file('${work}/copy')! != os.read_file('${identity}.pub')! {
		return error('SFTP copy differs from the source')
	}
	password_smoke(work, identity, common)!
}

fn main() {
	if os.args.len == 2 && os.args[1].contains('password:') {
		println(os.getenv('VINIX_SSH_TEST_PASSWORD'))
		return
	}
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
		eprintln('VINIX SSH SERVER: FAIL: ${err}')
		status = 1
	}
	if status == 0 {
		println('VINIX SSH SERVER: PASS')
		flush_stdout()
	}
	if os.getpid() != 1 {
		exit(status)
	}
	for {
		C.pause()
	}
}
