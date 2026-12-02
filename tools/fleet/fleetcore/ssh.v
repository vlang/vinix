// SPDX-License-Identifier: GPL-2.0-or-later
module fleetcore

import os

pub enum Stdin {
	disabled
	terminal
	pipe
}

// OpenSSH joins the command words for a remote shell. Use fixed command names
// and validated shell-safe values for every word.
pub fn ssh_arguments(ssh string, pins string, host Host, stdin Stdin, command []string) []string {
	mut args := [ssh, '-F', '/dev/null', '-S', 'none', '-p', host.port.str(), '-l', host.user,
		'-o', 'BatchMode=yes', '-o', 'StrictHostKeyChecking=yes', '-o', 'HostKeyAlgorithms=ssh-ed25519',
		'-o', 'HostKeyAlias=${host.alias()}', '-o', 'UserKnownHostsFile="${pins}"', '-o',
		'GlobalKnownHostsFile=none', '-o', 'CheckHostIP=no', '-o', 'UpdateHostKeys=no', '-o',
		'ClearAllForwardings=yes', '-o', 'ForwardAgent=no', '-o', 'ForwardX11=no', '-o',
		'ConnectTimeout=8', '-o', 'ServerAliveInterval=15', '-o', 'ServerAliveCountMax=2']
	match stdin {
		.disabled { args << ['-T', '-n'] }
		.terminal { args << '-t' }
		.pipe { args << ['-T', '-o', 'PreferredAuthentications=publickey'] }
	}
	args << ['--', host.address]
	args << command
	return args
}

pub fn ssh_pins(work string, hosts []Host) !string {
	path := os.abs_path(os.join_path(work, 'known_hosts'))
	// OpenSSH expands percent and environment tokens even in quoted settings.
	if path.bytes().any(it < 32 || it == 127 || it in [u8(`%`), `$`, `"`, `\\`]) {
		return error('temporary directory path is incompatible with OpenSSH host pinning')
	}
	os.write_file(path, hosts.map('${it.alias()} ssh-ed25519 ${it.key}\n').join(''))!
	return path
}

