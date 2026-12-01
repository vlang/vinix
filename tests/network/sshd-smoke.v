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

fn development_smoke(work string, identity string) ! {
	host_key := os.read_file('/etc/ssh/ssh_host_ed25519_key.pub')!.fields()
	if host_key.len < 2 || host_key[0] != 'ssh-ed25519' {
		return error('missing Ed25519 host key')
	}
	known_hosts := '${work}/development_hosts'
	os.write_file(known_hosts, '[127.0.0.1]:2223 ${host_key[0]} ${host_key[1]}\n')!
	ssh := ['/usr/bin/ssh', '-F', '/dev/null', '-o', 'ConnectTimeout=3', '-o',
		'StrictHostKeyChecking=yes', '-o', 'HostKeyAlgorithms=ssh-ed25519', '-o',
		'GlobalKnownHostsFile=/dev/null', '-o', 'UserKnownHostsFile=${known_hosts}', '-o',
		'IdentityAgent=none', '-o', 'IdentitiesOnly=yes', '-o', 'BatchMode=yes', '-i', identity]
	remote := [...ssh, '-p', '2223', 'ssh-test@127.0.0.1']
	checkout := '${work}/project'
	git_ssh := ssh.map(os.quoted_path(it)).join(' ')
	git := ['/usr/bin/git', '-c', 'core.sshCommand=${git_ssh}', '-c',
		'user.name=Vinix SSH fixture', '-c', 'user.email=ssh-fixture@localhost']
	repo := 'ssh://ssh-test@127.0.0.1:2223/home/ssh-test/project.git'
	checked([...remote,
		'umask 077 && /usr/bin/git init --bare --initial-branch=main "$HOME/project.git"'])!
	checked([...git, 'init', '--initial-branch=main', checkout])!
	source := 'fn main() { println("first revision") }\n'
	os.write_file('${checkout}/main.v', source)!
	checked([...git, '-C', checkout, 'add', 'main.v'])!
	checked([...git, '-C', checkout, 'commit', '-m', 'Add project'])!
	checked([...git, '-C', checkout, 'push', repo, 'main'])!
	first := checked([...git, '-C', checkout, 'rev-parse', 'HEAD'])!.trim_space()
	user_id := checked(['/bin/busybox', 'id', '-u', 'ssh-test'])!.trim_space()
	group_id := checked(['/bin/busybox', 'id', '-g', 'ssh-test'])!.trim_space()
	if user_id == '0' || group_id == '0' {
		return error('development account is privileged')
	}
	account := checked([...remote, '/bin/busybox id -u && /bin/busybox id -g'])!.trim_space()
	if account != '${user_id}\n${group_id}' {
		return error('remote login did not use the ordinary account')
	}
	checked([...remote,
		'umask 077 && /usr/bin/git clone "$HOME/project.git" "$HOME/project"'])!
	if os.read_file('/home/ssh-test/project/main.v')! != source {
		return error('remote checkout differs from the pushed source')
	}
	changed := 'fn main() { println("remote revision") }\n'
	checked([...remote, 'cd "$HOME/project" && ' +
		"printf %s ${os.quoted_path(changed)} > main.v && " +
		'/usr/bin/git -c user.name=developer -c user.email=developer@localhost ' +
		'commit -am "Edit remotely" && /usr/bin/git push origin main'])!
	fetched := '${work}/fetched'
	checked([...git, 'clone', repo, fetched])!
	if os.read_file('${fetched}/main.v')! != changed
		|| checked([...git, '-C', fetched, 'rev-parse', 'HEAD^'])!.trim_space() != first {
		return error('SSH clone did not return the remote edit and its parent')
	}
	for path in ['/home/ssh-test/project.git', '/home/ssh-test/project'] {
		owner := checked(['/bin/busybox', 'stat', '-c', '%u:%g:%a', path])!.trim_space()
		if owner != '${user_id}:${group_id}:700' {
			return error('remote workspace has unexpected owner or mode: ${path} ${owner}')
		}
	}
	println('VINIX SSH DEVELOPMENT: PASS')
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
	development_smoke(work, identity)!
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
