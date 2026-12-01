// SPDX-License-Identifier: GPL-2.0-or-later
module main

import accountcore
import authclient
import authproto
import os
import sessioncore
import time

#include <fcntl.h>
#include <unistd.h>
#include <sys/reboot.h>

fn C.sync()
fn C.reboot(int) int
fn C.geteuid() u32

const active = '/etc/resolv.conf'
const automatic = '/etc/.vinix-dhcp-resolv.conf'
const marker = '/root/dns-reboot-phase'
const secret = '/root/dns-reboot-password'
const audit = '/var/log/vinix/auth.log'
const administrator = 'dns-admin'
const admin_tool = '/usr/bin/vinix-admin'
const static_address = '198.51.100.53'
const static_profile = '# Vinix static resolver v1\nnameserver ${static_address}\noptions attempts:2 timeout:2\n'
const console_path = $if arm64 { '/dev/console' } $else { '/dev/com1' }

fn checked(argv []string, input string) !string {
	mut process := os.new_process(argv[0])
	defer { process.close() }
	process.set_args(argv[1..])
	process.set_stdin_path(if input == '' { '/dev/null' } else { input })
	process.set_redirect_stdio_merged()
	process.run()
	output := process.stdout_slurp()
	process.wait()
	if process.code != 0 {
		return error('${argv[0]} ${argv[1..].join(' ')} failed (${process.code}): ${output}')
	}
	return output
}

fn review(args []string) !string {
	output := checked(['/sbin/init', '--as-admin', ...args], '')!
	for line in output.split_into_lines() {
		if line.starts_with('fingerprint\t') {
			fingerprint := line['fingerprint\t'.len..]
			if fingerprint.len == 64 { return fingerprint }
		}
	}
	return error('review did not return a fingerprint: ${output}')
}

fn fixture_account(database accountcore.Database) !accountcore.User {
	return database.user(administrator) or { return error('missing fixture administrator') }
}

fn verify_audit(action string) ! {
	uid := fixture_account(accountcore.Store{}.load()!)!.uid
	if !os.read_file(audit)!.contains('uid=${uid} run ${action} as ${administrator}: exit 0') {
		return error('missing authorized ${action} record for UID ${uid}')
	}
}

fn apply(args []string, action string) ! {
	os.write_file(secret, 'dns-reboot-fixture-password\n')!
	os.chmod(secret, 0o600)!
	defer { os.rm(secret) or {} }
	mut service := os.new_process('/usr/sbin/vinix-authd')
	service.run()
	defer {
		service.signal_term()
		service.wait()
		service.close()
	}
	for _ in 0 .. 100 {
		if mut reply := authclient.ask_root(authclient.default_socket, authproto.op_info) {
			ready := reply.code == authproto.status_ok
			reply.close()
			if ready {
				checked(['/sbin/init', '--as-admin', ...args], secret)!
				verify_audit(action)!
				return
			}
		}
		time.sleep(100 * time.millisecond)
	}
	return error('authentication service did not answer')
}

fn setup_account() ! {
	checked(['/usr/sbin/vinix-account', 'init'], '')!
	os.write_file(secret, 'dns-reboot-fixture-password\n')!
	os.chmod(secret, 0o600)!
	defer { os.rm(secret) or {} }
	checked(['/usr/sbin/vinix-account', 'add', administrator, 'DNS reboot administrator', 'admin'],
		secret)!
}

fn wait_dhcp(fallback string) !string {
	for _ in 0 .. 300 {
		if source := os.read_file(automatic) {
			if source.starts_with('# Vinix DHCP resolver v1\n')
				&& source.contains('\nnameserver 10.0.2.3\n')
				&& source.contains('\nnameserver ${fallback}\n') {
				return source
			}
		}
		time.sleep(100 * time.millisecond)
	}
	return error('DHCP did not publish the guest lease and this boot’s fallback ${fallback}: ${os.read_file(automatic) or { '' }}')
}

fn resolver_stat(path string) !os.Stat {
	info := os.lstat(path)!
	if info.dev != os.stat('/')!.dev || info.uid != 0 || info.mode & 0o177777 != 0o100644 {
		return error('${path} is not a root-owned regular resolver file on the ext2 root')
	}
	return info
}

fn verify_static() !u64 {
	info := resolver_stat(active)!
	if os.read_file(active)! != static_profile || info.inode == resolver_stat(automatic)!.inode {
		return error('the requested static resolver was not installed independently')
	}
	return info.inode
}

fn verify_dhcp(source string) !u64 {
	info := resolver_stat(active)!
	if os.read_file(active)! != source || info.inode != resolver_stat(automatic)!.inode
		|| info.nlink != 2 {
		return error('the active resolver does not refer to the live DHCP source')
	}
	return info.inode
}

fn serial(line string) {
	fd := C.open(&char(console_path.str), C.O_WRONLY)
	if fd >= 0 {
		text := line + '\n'
		C.write(fd, text.str, uint(text.len))
		C.close(fd)
	} else {
		println(line)
	}
}

fn qualify() ! {
	if !os.read_file('/proc/mounts')!.split_into_lines().any(it.starts_with('/dev/root / ext2 ')) {
		return error('expected the installed ext2 root')
	}
	phase := if os.exists(marker) { os.read_file(marker)!.split_into_lines() } else { []string{} }
	match if phase.len == 0 { 'install' } else { phase[0] } {
		'install' {
			wait_dhcp('192.0.2.53')!
			setup_account()!
			fingerprint := review(['dns-review-static', static_address])!
			apply(['dns-apply-static', fingerprint, static_address], 'network-dns-static')!
			inode := verify_static()!
			os.write_file(marker, 'static\n${inode}\n')!
			serial('HWTEST STEP static applied on installed ext2 root')
		}
		'static' {
			source := wait_dhcp('192.0.2.54')!
			if phase.len != 2 || verify_static()!.str() != phase[1] {
				return error('the original static resolver inode did not survive reboot')
			}
			verify_audit('network-dns-static')!
			fingerprint := review(['dns-review-dhcp'])!
			apply(['dns-apply-dhcp', fingerprint], 'network-dns-dhcp')!
			inode := verify_dhcp(source)!
			os.write_file(marker, 'dhcp\n${inode}\n')!
			serial('HWTEST STEP static survived fresh DHCP publication and DHCP was restored')
		}
		'dhcp' {
			source := wait_dhcp('192.0.2.55')!
			if phase.len != 2 || verify_dhcp(source)!.str() != phase[1] {
				return error('the restored live resolver inode did not survive reboot')
			}
			verify_audit('network-dns-static')!
			verify_audit('network-dns-dhcp')!
			serial('HWTEST STEP restored DHCP followed a fresh publication on reboot')
			serial('HWTEST PASS managed-dns-reboot')
		}
		else { return error('unknown installed fixture phase') }
	}
}

fn as_admin(args []string) ! {
	database := accountcore.Store{}.load()!
	account := fixture_account(database)!
	sessioncore.become(database, account)!
	if C.geteuid() != account.uid || account.uid < 1000 { return error('expected an ordinary UID') }
	os.execvp(admin_tool, ['network', ...args])!
}

fn main() {
	if os.args.len >= 3 && os.args[1] == '--as-admin' {
		as_admin(os.args[2..]) or {
			eprintln(err)
			exit(1)
		}
		return
	}
	serial('HWTEST START managed-dns-reboot')
	qualify() or { serial('HWTEST FAIL managed-dns-reboot: ${err.msg()}') }
	C.sync()
	C.reboot(0x4321fedc)
	for { time.sleep(time.second) }
}
