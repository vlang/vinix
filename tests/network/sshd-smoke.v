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

fn smoke() ! {
	work := checked(['/bin/busybox', 'mktemp', '-d', '/root/vinix-sshd.XXXXXX'])!.trim_space()
	defer { os.rmdir_all(work) or {} }
	identity := '${work}/identity'
	checked(['/usr/bin/ssh-keygen', '-q', '-t', 'ed25519', '-N', '', '-f', identity])!
	checked(['/usr/bin/ssh-keygen', '-A'])!
	checked(['/usr/sbin/sshd', '-t'])!
	config := checked(['/usr/sbin/sshd', '-T'])!.split_into_lines()
	for setting in ['passwordauthentication no', 'kbdinteractiveauthentication no',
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
	options := ['-F', '/dev/null', '-o', 'BatchMode=yes', '-o', 'ConnectTimeout=3', '-o',
		'StrictHostKeyChecking=accept-new', '-o', 'UserKnownHostsFile=${work}/known_hosts', '-o',
		'IdentitiesOnly=yes']
	mut login := os.Result{}
	for _ in 0 .. 30 {
		login = os.exec(['/usr/bin/ssh', ...options, '-i', identity, '-p', '2222', 'root@127.0.0.1',
			'/usr/bin/id -u'])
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
