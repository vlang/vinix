// SPDX-License-Identifier: GPL-2.0-or-later
module main

import desktop.diagnosticlog
import json2
import net
import os
import time

#include <fcntl.h>
#include <signal.h>
#include <sys/socket.h>
#include <sys/un.h>
#include <unistd.h>
#include <sys/wait.h>
#include <sys/mount.h>
#include <sys/reboot.h>

fn C.fork() int
fn C.setgid(u32) int
fn C.setuid(u32) int
fn C.waitpid(int, &i32, int) int
fn C.pause() int
fn C.dup2(int, int) int
fn C.kill(int, int) int
fn C.mount(&char, &char, &char, u64, voidptr) int
fn C.reboot(int) int
fn C.execv(&char, &&char) int
fn C._exit(int)
fn C.socket(int, int, int) int
fn C.connect(int, voidptr, u32) int

struct C.sockaddr_un {
mut:
	sun_family u16
	sun_path   [108]char
}

const admin = '/usr/bin/vinix-admin'
const system = '/usr/sbin/vinix-system'
const diagnostics = '/usr/bin/vinix-diagnostics'
const endpoint = '127.0.0.1:22244'
const reloaded_endpoint = '127.0.0.1:22245'
const endpoint_v6 = '[::1]:22244'
const reloaded_endpoint_v6 = '[::1]:22245'
const config_path = '/etc/ssh/sshd_config'
const common_config = 'PerSourcePenalties no\nInclude /etc/ssh/sshd_config.d/*.conf\n'
const listener_config = 'ListenAddress 127.0.0.1\nListenAddress ::1\n' + common_config
const sshd_path = '/usr/sbin/sshd'
const notify_path = '/run/vinix/ssh-service-notify.sock'
const ssh_dropin = '/etc/ssh/sshd_config.d/90-vinix.conf'
const host_key = '/etc/ssh/ssh_host_ed25519_key'
const ssh_profile = '/root/.vinix-ssh.json'
const journal_path = '/var/log/vinix-diagnostics/events.jsonl'
const check_ok = 'OpenSSH configuration and host keys passed validation'
const check_refused = 'vinix-system: OpenSSH configuration or host keys failed validation'

fn capture(argv []string) os.Result {
	mut command := os.new_process(argv[0])
	defer { command.close() }
	command.set_args(argv[1..])
	command.set_redirect_stdio_merged()
	command.set_stdin_path('/dev/null')
	command.run()
	output := command.stdout_slurp()
	command.wait()
	return os.Result{ exit_code: command.code, output: output }
}

fn checked(argv []string) !string {
	result := capture(argv)
	if result.exit_code != 0 { return error('${argv[0]} failed: ${result.output}') }
	return result.output
}

fn state(verb string, expected string) ! {
	result := checked([admin, 'services', 'ssh-${verb}'])!
	if !result.contains('Managed OpenSSH listener ${expected}') { return error(result) }
}

fn capture_separate(argv []string) (int, string, string) {
	mut command := os.new_process(argv[0])
	defer { command.close() }
	command.set_args(argv[1..])
	command.set_redirect_stdio()
	command.set_stdin_path('/dev/null')
	command.run()
	output := command.stdout_slurp()
	diagnostics_output := command.stderr_slurp()
	command.wait()
	return command.code, output, diagnostics_output
}

fn require_status_json(running bool, profile_present bool) ! {
	check_status_json([admin, 'services', 'ssh-status-json'], running, profile_present)!
}

fn check_status_json(argv []string, running bool, profile_present bool) ! {
	code, output, diagnostics_output := capture_separate(argv)
	expected := '{"version":1,"running":${running},"boot_profile_present":${profile_present}}\n'
	if code != 0 || output != expected {
		return error('unexpected SSH status JSON: ${output}${diagnostics_output}')
	}
}

fn require_openssh(address string) ! {
	mut client := net.dial_tcp(address)!
	defer { client.close() or {} }
	client.set_read_timeout(2 * time.second)
	mut line := []u8{len: 80}
	count := client.read(mut line)!
	if !line[..count].bytestr().starts_with('SSH-2.0-OpenSSH_') {
		return error('listener did not speak OpenSSH')
	}
}

fn require_closed(address string) ! {
	if mut client := net.dial_tcp(address) {
		client.close() or {}
		return error('${address} still accepts connections')
	}
}

fn send_wrong_sender_ready() bool {
	fd := C.socket(C.AF_UNIX, C.SOCK_DGRAM, 0)
	if fd < 0 { return false }
	defer { C.close(fd) }
	mut address := C.sockaddr_un{ sun_family: u16(C.AF_UNIX) }
	unsafe { vmemcpy(&address.sun_path[0], notify_path.str, notify_path.len) }
	return C.connect(fd, &address, sizeof(address)) == 0
		&& C.send(fd, c'READY=1', 7, C.MSG_NOSIGNAL) == 7
}

fn run_delayed_sshd() {
	if os.args[1] == '-D' {
		if os.getenv('NOTIFY_SOCKET') != '' {
			child := C.fork()
			if child == 0 { C._exit(if send_wrong_sender_ready() { 0 } else { 1 }) }
			mut status := i32(0)
			if child < 0 || C.waitpid(child, &status, 0) != child || status != 0 { C._exit(126) }
		}
		time.sleep(time.second)
	}
	mut argv := []&char{cap: os.args.len + 1}
	for arg in os.args { argv << &char(arg.str) }
	argv << &char(unsafe { nil })
	C.execv(c'/usr/sbin/sshd.pam', &argv[0])
	C._exit(127)
}

fn check_occupied_listener() ! {
	os.write_file(config_path, 'ListenAddress 127.0.0.1:22243\n' + common_config)!
	mut occupied := net.listen_tcp(.ip, '127.0.0.1:22243', net.ListenOptions{})!
	defer { occupied.close() or {} }
	os.rm(sshd_path)!
	defer {
		os.rm(sshd_path) or {}
		os.symlink('sshd.pam', sshd_path) or {}
	}
	os.symlink('/sbin/init', sshd_path)!
	failed := capture([admin, 'services', 'ssh-start'])
	if failed.exit_code != 1 || !failed.output.contains('OpenSSH exited during startup (status 255)') {
		return error('delayed OpenSSH startup on an occupied port did not report its exit: ${failed.output}')
	}
	if os.exists(notify_path) || os.exists('/run/vinix/ssh-service.sock') {
		return error('refused startup retained a service socket')
	}
	println('Delayed OpenSSH startup refused the occupied port and ignored the unrelated notification')
}

fn check_ordinary_denial() ! {
	child := C.fork()
	if child == 0 {
		if C.setgid(1000) != 0 || C.setuid(1000) != 0 { exit(2) }
		denied := capture([admin, 'services', 'ssh-stop'])
		direct := capture([system, 'ssh', 'stop'])
		reload := capture([admin, 'services', 'ssh-reload'])
		reload_direct := capture([system, 'ssh', 'reload'])
		check := capture([admin, 'services', 'ssh-check'])
		check_direct := capture([system, 'ssh', 'check'])
		status_code, status_output, status_error := capture_separate([admin, 'services', 'ssh-status-json'])
		status_direct := capture([system, 'ssh', 'status-json'])
		enable := capture([admin, 'services', 'ssh-enable'])
		disable := capture([system, 'ssh', 'disable'])
		log := capture([diagnostics, 'show', '--system'])
		exit(if denied.exit_code != 0 && denied.output.contains('not permitted')
			&& direct.exit_code != 0 && direct.output.contains('only root')
			&& reload.exit_code != 0 && reload.output.contains('not permitted')
			&& reload_direct.exit_code != 0 && reload_direct.output.contains('only root')
			&& check.exit_code != 0 && check.output.contains('not permitted')
			&& check_direct.exit_code != 0 && check_direct.output.contains('only root')
			&& status_code != 0 && status_output == '' && status_error.contains('not permitted')
			&& status_direct.exit_code != 0 && status_direct.output.contains('only root')
			&& !status_direct.output.contains('"running"')
			&& enable.exit_code != 0 && enable.output.contains('not permitted')
			&& disable.exit_code != 0 && disable.output.contains('only root')
			&& log.exit_code != 0 && log.output.contains('require root') && !log.output.contains('sshd') {
			0
		} else {
			1
		})
	}
	mut status := i32(0)
	if child < 0 || C.waitpid(child, &status, 0) != child || status != 0 {
		return error('ordinary account reached the managed listener controls')
	}
}

fn events() ![]diagnosticlog.Event {
	text := checked([diagnostics, 'show', '--system'])!
	mut records := []diagnosticlog.Event{}
	for line in text.split_into_lines() {
		record := json2.decode[diagnosticlog.Event](line)!
		if record.kind in [.service_started, .service_start_failed, .service_exited, .service_stop_timeout,
			.service_reload_requested, .service_reload_failed] {
			if record.component != 'sshd' { return error('unexpected service component') }
			records << record
		}
	}
	return records
}

fn live_listener_pid(start_number int) !int {
	// The startup acknowledgement can arrive just before the journal write.
	for _ in 0 .. 30 {
		starts := events()!.filter(it.kind == .service_started)
		if starts.len == start_number && starts.last().pid > 1 {
			pid := starts.last().pid
			name := os.read_file('/proc/${pid}/comm') or { '' }
			if name.trim_space() in ['sshd', 'sshd.pam'] { return pid }
		}
		time.sleep(100 * time.millisecond)
	}
	return error('managed listener startup PID was not recorded')
}

fn wait_for_exit(pid int, signal int) ! {
	for _ in 0 .. 40 {
		for record in events()! {
			if record.kind == .service_exited && record.pid == pid {
				if record.value != signal { return error('wrong managed listener wait status') }
				return
			}
		}
		time.sleep(100 * time.millisecond)
	}
	return error('managed listener exit was not recorded')
}

fn wait_for_line(mut process os.Process, expected string) ! {
	mut output := ''
	for _ in 0 .. 100 {
		output += process.stdout_read()
		if output.split_into_lines().contains(expected) { return }
		if !process.is_alive() { break }
		time.sleep(100 * time.millisecond)
	}
	output += process.stdout_read()
	if output.split_into_lines().contains(expected) { return }
	return error('SSH session did not print ${expected}: ${output}')
}

fn refuse_reload(configuration string) ! {
	os.write_file(config_path, configuration)!
	invalid := capture([admin, 'services', 'ssh-reload'])
	if invalid.exit_code != 1 || !invalid.output.contains('failed validation') {
		return error('invalid reload had an unexpected outcome: ${invalid.output}')
	}
	require_openssh(endpoint)!
	require_closed(reloaded_endpoint)!
}

fn check_configuration() ! {
	result := checked([admin, 'services', 'ssh-check'])!
	if result.trim_space() != check_ok { return error('unexpected OpenSSH preflight output: ${result}') }
}

fn check_configuration_records(expected []diagnosticlog.Kind) ! {
	mut outcomes := []diagnosticlog.Kind{}
	for line in os.read_file(journal_path)!.split_into_lines() {
		record := json2.decode[diagnosticlog.Event](line)!
		if record.kind in [.service_check_passed, .service_check_failed] {
			if record.component != 'sshd' || record.pid != 0 || record.value != 0
				|| line != diagnosticlog.json_line(record) {
				return error('preflight record contains unexpected fields or details')
			}
			outcomes << record.kind
		}
	}
	if outcomes != expected { return error('unexpected preflight journal outcomes: ${outcomes}') }
}

fn check_reload() ! {
	pid := live_listener_pid(1)!
	identity := '/root/managed-client-key'
	checked(['/usr/bin/ssh-keygen', '-q', '-t', 'ed25519', '-N', '', '-f', identity])!
	os.mkdir('/root/.ssh', mode: 0o700)!
	os.cp(identity + '.pub', '/root/.ssh/authorized_keys')!
	mut client := os.new_process('/usr/bin/ssh')
	client.set_args(['-F', '/dev/null', '-o', 'BatchMode=yes', '-o', 'ConnectTimeout=3',
		'-o', 'StrictHostKeyChecking=accept-new', '-o', 'UserKnownHostsFile=/root/known_hosts',
		'-o', 'IdentitiesOnly=yes', '-i', identity, '-p', '22244', 'root@127.0.0.1',
		'/sbin/init ssh-reload-checkpoint'])
	client.set_redirect_stdio_merged()
	client.run()
	defer {
		if client.is_alive() { client.signal_kill() }
		client.wait()
		client.close()
	}
	wait_for_line(mut client, 'before-reload')!
	invalid_config := 'PrivateFixtureDirective private-configuration-token\n'
	os.write_file(config_path, invalid_config)!
	invalid := capture([admin, 'services', 'ssh-check'])
	if invalid.exit_code != 1 || invalid.output.trim_space() != check_refused {
		return error('standalone validation did not refuse invalid configuration with a fixed diagnostic')
	}
	refuse_reload(invalid_config)!
	checked(['/bin/busybox', 'mkfifo', '/etc/ssh/blocked-host-key'])!
	blocked_config := 'Port 22245\n' + listener_config + 'HostKey /etc/ssh/blocked-host-key\n'
	os.write_file(config_path, blocked_config)!
	started := time.sys_mono_now()
	blocked := capture([admin, 'services', 'ssh-check'])
	if blocked.exit_code != 1 || blocked.output.trim_space() != 'vinix-system: OpenSSH configuration validation timed out'
		|| time.sys_mono_now() - started < 4 * time.second {
		return error('standalone validation did not time out on a blocked host key')
	}
	reload_started := time.sys_mono_now()
	refuse_reload(blocked_config)!
	if time.sys_mono_now() - reload_started < 4 * time.second {
		return error('the blocked key fixture returned before reaching the validation deadline')
	}
	os.rm('/etc/ssh/blocked-host-key')!

	os.write_file(config_path, 'Port 22245\n' + listener_config)!
	check_configuration()!
	require_openssh(endpoint)!
	require_closed(reloaded_endpoint)!
	if live_listener_pid(1)! != pid || !client.is_alive() || os.exists(ssh_profile) {
		return error('standalone validation changed the listener, connection, or saved profile')
	}
	state('reload', 'reload requested')!
	for _ in 0 .. 40 {
		require_openssh(reloaded_endpoint) or {
			time.sleep(100 * time.millisecond)
			continue
		}
		break
	}
	require_openssh(reloaded_endpoint)!
	require_openssh(reloaded_endpoint_v6)!
	require_closed(endpoint)!
	require_closed(endpoint_v6)!
	if live_listener_pid(1)! != pid { return error('reload changed the listener PID') }
	if !client.is_alive() { return error('the authenticated SSH session ended during reload') }
	client.stdin_write('after-reload\n')
	wait_for_line(mut client, 'after-reload')!
	client.wait()
	if client.code != 0 { return error('SSH client failed after reload') }
	println('SSH reload preserved an authenticated session')
}

fn check_lifecycle_records() ! {
	state('start', 'running')!
	abnormal := live_listener_pid(2)!
	if C.kill(abnormal, C.SIGKILL) != 0 { return error('could not stop disposable test listener') }
	wait_for_exit(abnormal, C.SIGKILL)!
	state('status', 'stopped')!

	state('start', 'running')!
	stalled := live_listener_pid(3)!
	if C.kill(stalled, C.SIGSTOP) != 0 { return error('could not pause disposable test listener') }
	state('stop', 'stopped')!
	wait_for_exit(stalled, C.SIGKILL)!
	log := events()!
	timeouts := log.filter(it.kind == .service_stop_timeout)
	if timeouts.len != 1 || timeouts[0].pid != stalled {
		return error('missing or duplicate stop timeout')
	}
	starts := log.filter(it.kind == .service_started)
	exits := log.filter(it.kind == .service_exited)
	failed := log.filter(it.kind == .service_start_failed)
	reloads := log.filter(it.kind == .service_reload_requested)
	refused := log.filter(it.kind == .service_reload_failed)
	if starts.len != 3 || exits.len != 3 || failed.len != 2 || exits[0].pid != starts[0].pid
		|| failed.any(it.pid != 0 || it.value != 0) {
		return error('wrong managed listener lifecycle counts or identities')
	}
	if refused.len != 2 || reloads.len != 1 || refused.any(it.pid != starts[0].pid || it.value != 1)
		|| reloads[0].pid != starts[0].pid || reloads[0].value != 0 {
		return error('missing or incorrect managed reload journal outcomes')
	}
}

fn check_export() ! {
	exported := checked([diagnostics, 'export', '--system'])!
	if exported.contains('sshd') || exported.contains('time_unix') || exported.contains('pid')
		|| exported.contains('127.0.0.1') || exported.contains('component') || exported.contains('value')
		|| exported.contains('uptime_ms') || exported.contains('boot_id') {
		return error('aggregate export exposed private listener details')
	}
	summary := json2.decode[diagnosticlog.Summary](exported)!
	if summary.version != 1 || summary.events.len != 8
		|| !summary.events.any(it.kind == .service_started && it.count == 3)
		|| !summary.events.any(it.kind == .service_exited && it.count == 3)
		|| !summary.events.any(it.kind == .service_start_failed && it.count == 2)
		|| !summary.events.any(it.kind == .service_stop_timeout && it.count == 1)
		|| !summary.events.any(it.kind == .service_reload_requested && it.count == 1)
		|| !summary.events.any(it.kind == .service_reload_failed && it.count == 2)
		|| !summary.events.any(it.kind == .service_check_passed && it.count == 3)
		|| !summary.events.any(it.kind == .service_check_failed && it.count == 3) {
		return error('aggregate export did not count the private lifecycle outcomes')
	}
}

fn exercise() ! {
	os.chmod('/root', 0o700)!
	checked(['/usr/sbin/vinix-account', 'init'])!
	checked(['/usr/sbin/vinix-account', 'add', 'ssh-viewer'])!
	checked(['/bin/busybox', 'ip', 'link', 'set', 'lo', 'up'])!
	mut authd := start_authd()!
	defer {
		authd.signal_term()
		authd.wait()
	}
	help := checked([admin, 'help', 'services'])!
	if !help.contains('services ssh-start') || !help.contains('services ssh-stop')
		|| !help.contains('services ssh-reload') || !help.contains('services ssh-check')
		|| '  services ssh-status-json' !in help.split_into_lines() {
		return error('missing help')
	}
	os.write_file(config_path, 'Port 22244\n' + listener_config)!
	state('status', 'stopped')!
	require_status_json(false, false)!
	missing_key := capture([admin, 'services', 'ssh-check'])
	if missing_key.exit_code != 1 || missing_key.output.trim_space() != check_refused {
		return error('standalone validation accepted missing host keys or exposed daemon output')
	}
	if capture([admin, 'services', 'ssh-start']).exit_code == 0 {
		return error('startup accepted missing host keys')
	}
	checked(['/usr/bin/ssh-keygen', '-q', '-t', 'ed25519', '-N', '', '-f',
		'/etc/ssh/ssh_host_ed25519_key'])!
	check_configuration()!
	require_closed(endpoint)!
	if os.exists('/run/vinix/ssh-service.sock') || os.exists(ssh_profile) {
		return error('standalone validation created listener state or a saved profile')
	}
	check_occupied_listener()!
	state('status', 'stopped')!
	stopped := capture([admin, 'services', 'ssh-reload'])
	if stopped.exit_code == 0 || !stopped.output.contains('listener is stopped') {
		return error('reload operated on a stopped listener: ${stopped.output}')
	}
	os.write_file(config_path, 'Port 22244\n' + listener_config)!
	state('start', 'running')!
	defer { capture([admin, 'services', 'ssh-stop']) }
	state('start', 'running')!
	state('status', 'running')!
	require_status_json(true, false)!
	initial_checks := [diagnosticlog.Kind.service_check_failed, .service_check_passed]
	check_configuration_records(initial_checks)!
	check_ordinary_denial()!
	check_configuration_records(initial_checks)!
	require_openssh(endpoint)!
	require_openssh(endpoint_v6)!
	println('OpenSSH readiness covered both IPv4 and IPv6 listeners')
	check_reload()!
	require_status_json(true, false)!
	state('stop', 'stopped')!
	state('stop', 'stopped')!
	state('status', 'stopped')!
	require_closed(reloaded_endpoint)!
	check_lifecycle_records()!
	audit := os.read_file('/var/log/vinix/auth.log')!
	for action in ['start', 'status', 'status-json', 'stop', 'reload', 'check'] {
		if !audit.contains('uid=0 run system-ssh-${action} as root: exit 0') {
			return error('missing audit outcome for ${action}')
		}
	}
	if !audit.contains('uid=0 run system-ssh-reload as root: exit 1') {
		return error('missing refused reload audit outcome')
	}
	if !audit.contains('uid=0 run system-ssh-check as root: exit 1') {
		return error('missing refused standalone validation audit outcome')
	}
	dropin := os.read_file(ssh_dropin)!
	os.write_file(ssh_dropin, dropin.replace('PasswordAuthentication no', 'PasswordAuthentication yes'))!
	checked([admin, 'services', 'ssh-enable'])!
	profile := os.lstat(ssh_profile)!
	if profile.uid != 0 || profile.mode & 0o777 != 0o600 { return error('saved SSH profile is not private') }
	profile_bytes := os.read_file(ssh_profile)!
	require_status_json(false, true)!
	os.chmod(ssh_profile, 0o644)!
	unsafe_status := capture([admin, 'services', 'ssh-status-json'])
	os.chmod(ssh_profile, 0o600)!
	if unsafe_status.exit_code != 1
		|| unsafe_status.output.trim_space() != 'vinix-system: SSH file .vinix-ssh.json has unsafe ownership, permissions or size' {
		return error('unexpected SSH status refusal (${unsafe_status.exit_code}): ${unsafe_status.output}')
	}
	check_configuration()!
	if os.lstat(ssh_profile)!.inode != profile.inode || os.read_file(ssh_profile)! != profile_bytes {
		return error('standalone validation rewrote the saved SSH profile')
	}
	check_configuration_records([.service_check_failed, .service_check_passed, .service_check_failed,
		.service_check_failed, .service_check_passed, .service_check_passed])!
	check_export()!
	println('SSH preflight journal recorded fixed outcomes and aggregate counts')
	println('SSH preflight verified without changing listener or profile')
	os.write_file('/root/ssh-expected-host.pub', os.read_file(host_key + '.pub')!)!
	println('SSH persistence saved before reboot')
	flush_stdout()
	C.reboot(0x4321fedc)
	return error('reboot did not complete')
}

fn start_authd() !&os.Process {
	mut authd := os.new_process('/usr/sbin/vinix-authd')
	authd.run()
	for _ in 0 .. 100 {
		if os.exists('/run/vinix/auth.sock') { return authd }
		time.sleep(30 * time.millisecond)
	}
	authd.signal_term()
	authd.wait()
	return error('authentication service did not become ready')
}

fn mount_persistent_root() ! {
	for device in ['/dev/vda', '/dev/vdb', '/dev/sd0', '/dev/sd1'] {
		if C.mount(device.str, c'/root', c'ext2', 0, unsafe { nil }) == 0 { return }
	}
	return error('could not mount the persistent SSH test disk')
}

fn check_after_reboot() ! {
	if os.exists(host_key) || os.exists(config_path)
		|| !os.read_file(ssh_dropin)!.contains('PasswordAuthentication no') {
		return error('second boot did not begin with fresh SSH configuration')
	}
	checked(['/usr/sbin/vinix-account', 'init'])!
	mut authd := start_authd()!
	defer {
		authd.signal_term()
		authd.wait()
	}
	require_status_json(false, true)!
	checked([system, 'ssh', 'boot'])!
	require_status_json(true, true)!
	require_openssh(reloaded_endpoint)!
	require_openssh(reloaded_endpoint_v6)!
	require_closed(endpoint)!
	if os.read_file(host_key + '.pub')! != os.read_file('/root/ssh-expected-host.pub')!
		|| os.lstat(host_key)!.mode & 0o777 != 0o600
		|| !os.read_file(ssh_dropin)!.contains('PasswordAuthentication yes') {
		return error('saved host identity or password setting changed after reboot')
	}
	check_status_json(['/usr/bin/ssh', '-F', '/dev/null', '-o', 'BatchMode=yes', '-o', 'ConnectTimeout=3',
		'-o', 'StrictHostKeyChecking=yes', '-o', 'HostKeyAlias=[127.0.0.1]:22244',
		'-o', 'UserKnownHostsFile=/root/known_hosts', '-o', 'IdentitiesOnly=yes', '-i',
		'/root/managed-client-key', '-p', '22245', 'root@127.0.0.1', admin, 'services',
		'ssh-status-json'], true, true)!
	println('SSH status JSON returned exact output over a pinned login')
	// ssh-stop applies to this boot, and a restarted graphical manager must not
	// undo it when it runs the same boot command again.
	checked([system, 'ssh', 'stop'])!
	checked([system, 'ssh', 'boot'])!
	require_closed(reloaded_endpoint)!
	require_status_json(false, true)!
	checked([system, 'ssh', 'disable'])!
	if os.exists('/root/.vinix-ssh.json') { return error('ssh-disable retained the saved profile') }
	require_status_json(false, false)!
	check_configuration_records([])!
	println('SSH persistence kept the identity and settings after reboot')
	println('SSH status JSON verified listener and profile across reboot')
}

fn qualify() ! {
	mount_persistent_root()!
	if os.exists('/root/ssh-expected-host.pub') { check_after_reboot()! } else { exercise()! }
}

fn main() {
	if os.args.len >= 2 && os.args[0] == sshd_path { run_delayed_sshd() }
	if os.args.len == 2 && os.args[1] == 'ssh-reload-checkpoint' {
		println('before-reload')
		flush_stdout()
		if os.get_line() != 'after-reload' { exit(1) }
		println('after-reload')
		return
	}
	$if amd64 {
		fd := C.open(c'/dev/com1', C.O_WRONLY)
		if fd >= 0 {
			C.dup2(fd, 1)
			C.dup2(fd, 2)
			C.close(fd)
		}
	}
	println('HWTEST START managed-ssh')
	flush_stdout()
	qualify() or {
		println('HWTEST FAIL managed-ssh: ${err}')
		exit(1)
	}
	println('HWTEST PASS managed-ssh')
	flush_stdout()
	for { C.pause() }
}
