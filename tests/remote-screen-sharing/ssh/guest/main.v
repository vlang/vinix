// SPDX-License-Identifier: GPL-2.0-or-later
module main

import desktop.remoteshare
import desktop.sessionipc
import net
import os
import time

#include <fcntl.h>
#include <poll.h>
#include <signal.h>
#include <sys/wait.h>
#include <unistd.h>

fn C.fork() int
fn C.setgid(u32) int
fn C.setuid(u32) int
fn C.kill(int, int) int
fn C.waitpid(int, &i32, int) int
fn C.pause() int
fn C.dup2(int, int) int

const work = '/root/screen-sharing-ssh'
const control = '/run/screen-sharing-ssh'
const owner = 'share-owner'
const other = 'share-other'
const ssh_port = 22242
const rfb_version = 'RFB 003.008\n'
const file_fixture = 'ordinary file\x00forwarded over SSH\n'

fn report(line string) {
	println(line)
	flush_stdout()
}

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

fn runtime(uid u32) string {
	return '/run/user/${uid}'
}

fn socket_path(uid u32) string {
	return '${runtime(uid)}/vinix-session.${uid}/screen-share'
}

fn setup_user(user string) !u32 {
	checked(['/usr/sbin/vinix-account', 'add', user])!
	uid := checked(['/bin/busybox', 'id', '-u', user])!.trim_space().u32()
	if uid < 1000 { return error('test account must be ordinary') }
	key := '${work}/${user}'
	checked(['/usr/bin/ssh-keygen', '-q', '-t', 'ed25519', '-N', '', '-f', key])!
	ssh_dir := '/home/${user}/.ssh'
	os.mkdir(ssh_dir, mode: 0o700)!
	os.chown(ssh_dir, int(uid), int(uid))!
	authorized := '${ssh_dir}/authorized_keys'
	os.cp(key + '.pub', authorized)!
	os.chmod(authorized, 0o600)!
	os.chown(authorized, int(uid), int(uid))!
	$if external_graphical_ssh ? {
		mut external_key := if user == owner { '/root/graphical-viewer-key.pub' } else { '' }
		$if graphical_ssh_audio ? {
			if user == other { external_key = '/root/graphical-other-key.pub' }
		}
		if external_key != '' {
			mut keys := os.open_append(authorized)!
			defer { keys.close() }
			keys.write_string(os.read_file(external_key)!)!
		}
	}
	return uid
}

fn ssh_args(user string) []string {
	return ['-F', '/dev/null', '-n', '-o', 'BatchMode=yes', '-o', 'ConnectTimeout=5', '-o',
		'ExitOnForwardFailure=yes', '-o', 'StrictHostKeyChecking=yes', '-o',
		'UserKnownHostsFile=${work}/known_hosts', '-o', 'IdentitiesOnly=yes', '-p', ssh_port.str(),
		'-i', '${work}/${user}']
}

fn wait_path(path string, present bool, deadline i64) ! {
	for sessionipc.monotonic_millis() < deadline {
		if os.exists(path) == present { return }
		time.sleep(25 * time.millisecond)
	}
	return error('timed out waiting for ${path} presence=${present}')
}

fn start_forward(user string, port int, destination string) &os.Process {
	mut tunnel := os.new_process('/usr/bin/ssh')
	tunnel.set_args([...ssh_args(user), '-N', '-L', '127.0.0.1:${port}:${destination}',
		'${user}@127.0.0.1'])
	tunnel.run()
	return tunnel
}

fn stop_child(mut process os.Process) {
	if process.is_alive() { process.signal_term() }
	process.wait()
	process.close()
}

fn connect_viewer(mut tunnel os.Process, port int) !&net.TcpConn {
	deadline := sessionipc.monotonic_millis() + 8000
	for sessionipc.monotonic_millis() < deadline && tunnel.is_alive() {
		viewer := net.dial_tcp('127.0.0.1:${port}') or {
			time.sleep(50 * time.millisecond)
			continue
		}
		return viewer
	}
	return error('SSH did not open the loopback RFB listener on ${port}')
}

struct Indicator {
	fd      i32
	events  i16
	revents i16
}

fn readable(fd int, timeout int) bool {
	mut indicator := Indicator{ fd: i32(fd), events: C.POLLIN }
	return C.poll(voidptr(&indicator), 1, timeout) > 0
}

fn receive(viewer &net.TcpConn, length int) ![]u8 {
	data := []u8{len: length}
	sessionipc.session_read_exact(viewer.sock.handle, data.data, length, 5000)!
	return data
}

fn expected(viewer &net.TcpConn, bytes []u8) ! {
	if receive(viewer, bytes.len)! != bytes { return error('unexpected RFB reply') }
}

fn disconnected(viewer &net.TcpConn) ! {
	mut byte := u8(0)
	fd := viewer.sock.handle
	if !readable(fd, 5000) || C.read(fd, &byte, 1) != 0 {
		return error('forwarded viewer did not see EOF')
	}
}

fn handshake(mut viewer net.TcpConn) ! {
	expected(viewer, rfb_version.bytes())!
	viewer.write_string(rfb_version)!
	expected(viewer, [u8(1), 1])!
	viewer.write([u8(1)])!
	expected(viewer, [u8(0), 0, 0, 0])!
	viewer.write([u8(1)])!
	header := receive(viewer, 24)!
	if header[..4] != [u8(0), 2, 0, 1] || header[4] != 32 || header[7] != 1
		|| header[20..] != [u8(0), 0, 0, 20] {
		return error('unexpected framebuffer initialization')
	}
	expected(viewer, 'Vinix Screen Sharing'.bytes())!
}

fn verify_frame(mut viewer net.TcpConn) ! {
	viewer.write([u8(3), 0, 0, 0, 0, 0, 0, 2, 0, 1])!
	expected(viewer, [u8(0), 0, 0, 1, 0, 0, 0, 0, 0, 2, 0, 1, 0, 0, 0, 0, 0x56, 0x34, 0x12, 0,
		0xab, 0x89, 0x67, 0])!
}

// The transport fixture simulates the local consent click out of band. Only
// PID 1 can write the approval and stop files. The provider is the production
// server running with the real ordinary user's UID and canonical socket path.
fn provider(uid u32) ! {
	if C.setgid(uid) != 0 || C.setuid(uid) != 0 || C.geteuid() != uid {
		return error('could not enter the screen owner account')
	}
	mut server := remoteshare.Server{}
	defer { server.stop() }
	server.invite(sessionipc.monotonic_millis())!
	pixels := [u32(0x123456), 0x6789ab]!
	frame := remoteshare.Frame{ pixels: unsafe { &pixels[0] }, width: 2, height: 1, stride: 2 }
	deadline := sessionipc.monotonic_millis() + 60000
	mut accepted := false
	mut revoked := false
	mut offered := false
	mut armed := false
	for sessionipc.monotonic_millis() < deadline {
		now := sessionipc.monotonic_millis()
		server.tick(frame, true, now)
		if server.phase() == .consent && os.exists(control + '/approve') {
			if !server.approve_with_access(frame, now, .control) {
				return error('local approval failed')
			}
			accepted = true
		}
		if event := server.take_input() {
			if !accepted || revoked || event != remoteshare.InputEvent{ kind: .key, key: 97, down: true } {
				return error('unexpected remote input')
			}
			server.revoke_control()
			if server.controlling() || server.phase() != .sharing {
				return error('local revocation did not preserve the view')
			}
			revoked = true
			os.write_file(runtime(uid) + '/control-revoked', '')!
		}
		if revoked && !offered && os.exists(control + '/offer-file') {
			source := '/home/${owner}/share-fixture'
			os.write_file(source, file_fixture)!
			if !server.offer_file(source, now) { return error('local file offer failed') }
			offered = true
		}
		if revoked && !armed && os.exists(control + '/receive-file') {
			if !server.arm_upload(now) { return error('could not arm local file receive') }
			armed = true
		}
		if server.upload_phase() == .ready && os.exists(control + '/save-file') {
			if server.save_upload('/home/${owner}/share-fixture', now) {
				return error('upload replaced the offered file')
			}
			if !server.save_upload('/home/${owner}/incoming-fixture', now) {
				return error('local save of the received file failed')
			}
		}
		if revoked && os.exists(control + '/stop') {
			server.stop()
			return
		}
		time.sleep(10 * time.millisecond)
	}
	return error('screen-sharing provider timed out')
}

fn verify_file_forward(uid u32) ! {
	remote := socket_path(uid) + '-file'
	if os.exists(remote) { return error('file socket appeared before the local offer') }
	os.write_file(control + '/offer-file', '')!
	wait_path(remote, true, sessionipc.monotonic_millis() + 5000)!
	mut denied := start_forward(other, 22245, remote)
	defer { stop_child(mut denied) }
	mut foreign := connect_viewer(mut denied, 22245)!
	defer { foreign.close() or {} }
	disconnected(foreign)!
	if !os.exists(remote) { return error('another SSH account consumed the file offer') }
	local := work + '/file.sock'
	mut allowed := os.new_process('/usr/bin/ssh')
	allowed.set_args([...ssh_args(owner), '-N', '-L', '${local}:${remote}', '${owner}@127.0.0.1'])
	allowed.run()
	defer { stop_child(mut allowed) }
	wait_path(local, true, sessionipc.monotonic_millis() + 5000)!
	output := work + '/received-file'
	checked(['/usr/bin/curl', '-q', '--fail', '--silent', '--show-error', '--http1.0', '--max-time',
		'10', '--remove-on-error', '--noproxy', '*', '--unix-socket', local, '--output', output,
		'http://localhost/file'])!
	if os.read_file(output)! != file_fixture { return error('incorrect bytes from the offered file') }
	wait_path(remote, false, sessionipc.monotonic_millis() + 5000)!
	report('HWTEST INFO screen-sharing-ssh selected file downloaded once through OpenSSH')
}

fn verify_upload_forward(uid u32) ! {
	remote := socket_path(uid) + '-upload'
	if os.exists(remote) { return error('upload socket appeared before local consent') }
	os.write_file(control + '/receive-file', '')!
	wait_path(remote, true, sessionipc.monotonic_millis() + 5000)!
	mut denied := start_forward(other, 22246, remote)
	defer { stop_child(mut denied) }
	mut foreign := connect_viewer(mut denied, 22246)!
	defer { foreign.close() or {} }
	disconnected(foreign)!
	if !os.exists(remote) { return error('another SSH account consumed the upload') }
	local := work + '/upload.sock'
	mut allowed := os.new_process('/usr/bin/ssh')
	allowed.set_args([...ssh_args(owner), '-N', '-L', '${local}:${remote}', '${owner}@127.0.0.1'])
	allowed.run()
	defer { stop_child(mut allowed) }
	wait_path(local, true, sessionipc.monotonic_millis() + 5000)!
	source := work + '/upload-bytes'
	payload := '\x00upload\xff' + file_fixture
	os.write_file(source, payload)!
	checked(['/usr/bin/curl', '-q', '--fail', '--silent', '--show-error', '--http1.0', '--max-time',
		'10', '--noproxy', '*', '--unix-socket', local, '--header', 'Expect:', '--data-binary',
		'@' + source, 'http://localhost/file'])!
	wait_path(remote, false, sessionipc.monotonic_millis() + 5000)!
	destination := '/home/${owner}/incoming-fixture'
	if os.exists(destination) { return error('peer upload wrote a file before local save') }
	os.write_file(control + '/save-file', '')!
	wait_path(destination, true, sessionipc.monotonic_millis() + 5000)!
	if os.read_file(destination)! != payload || os.read_file('/home/${owner}/share-fixture')! != file_fixture {
		return error('local save changed the incoming bytes or the preexisting file')
	}
	report('HWTEST INFO screen-sharing-ssh uploaded file saved only after local approval')
}

fn forward_and_view(uid u32) ! {
	path := socket_path(uid)
	mut denied := start_forward(other, 22243, path)
	defer { stop_child(mut denied) }
	mut denied_viewer := connect_viewer(mut denied, 22243)!
	defer { denied_viewer.close() or {} }
	disconnected(denied_viewer)!
	if !denied.is_alive() || !os.exists(path) {
		return error('wrong account disturbed the pending invitation')
	}
	report('HWTEST INFO screen-sharing-ssh other account refused')
	mut tunnel := start_forward(owner, 22244, path)
	defer { stop_child(mut tunnel) }
	mut viewer := connect_viewer(mut tunnel, 22244)!
	defer { viewer.close() or {} }
	wait_path(path, false, sessionipc.monotonic_millis() + 5000)!
	if readable(viewer.sock.handle, 300) { return error('RFB data arrived before local approval') }
	report('HWTEST INFO screen-sharing-ssh viewer silent before consent')
	os.write_file(control + '/approve', '')!
	handshake(mut viewer)!
	verify_frame(mut viewer)!
	viewer.write([u8(4), 1, 0, 0, 0, 0, 0, 97])!
	wait_path(runtime(uid) + '/control-revoked', true, sessionipc.monotonic_millis() + 5000)!
	viewer.write([u8(4), 1, 0, 0, 0, 0, 0, 98])!
	verify_frame(mut viewer)!
	report('HWTEST INFO screen-sharing-ssh framebuffer and control verified')
	verify_file_forward(uid)!
	verify_upload_forward(uid)!
	os.write_file(control + '/stop', '')!
	disconnected(viewer)!
	report('HWTEST INFO screen-sharing-ssh consent revoked and viewer disconnected')
}

fn smoke() ! {
	os.mkdir(work, mode: 0o700)!
	os.mkdir(control, mode: 0o755)!
	checked(['/usr/sbin/vinix-account', 'init'])!
	uid := setup_user(owner)!
	other_uid := setup_user(other)!
	if uid == other_uid { return error('test accounts must have distinct UIDs') }
	os.mkdir_all('/run/user', mode: 0o755)!
	mut host_key := '/etc/ssh/ssh_host_ed25519_key'
	mut listen_address := '127.0.0.1'
	$if external_graphical_ssh ? {
		// The kernel's Virtio Ethernet driver requests DHCP when it attaches.
		host_key = '/root/graphical-host-key'
		listen_address = '0.0.0.0'
	} $else {
		checked(['/usr/bin/ssh-keygen', '-A'])!
	}
	public_key := os.read_file(host_key + '.pub')!.trim_space()
	os.write_file(work + '/known_hosts', '[127.0.0.1]:${ssh_port} ${public_key}\n')!
	// OpenSSH 9.9p2 gates the Unix-socket channel on local TCP forwarding,
	// too. Enable only local forwarding for the two fixture accounts.
	config_path := '/etc/ssh/sshd_config'
	config_text := os.read_file(config_path)!
	os.write_file(config_path, config_text + '\nMatch User ${owner},${other}\n\tAllowTcpForwarding local\n\tAllowStreamLocalForwarding local\n')!
	options := ['-4', '-p', ssh_port.str(), '-o', 'ListenAddress=${listen_address}', '-o',
		'PidFile=${work}/sshd.pid', '-o', 'PerSourcePenalties=no', '-h', host_key]
	for user in [owner, other] {
		config := checked(['/usr/sbin/sshd', '-T', '-C', 'user=${user},host=localhost,addr=127.0.0.1',
			...options])!.split_into_lines()
		for expected_setting in ['usepam yes', 'pamservicename vinix-sshd',
			'allowstreamlocalforwarding local', 'allowtcpforwarding local', 'passwordauthentication no'] {
			if expected_setting !in config {
				return error('missing sshd setting for ${user}: ${expected_setting}')
			}
		}
	}
	mut daemon := os.new_process('/usr/sbin/sshd')
	daemon.set_args(['-D', '-e', ...options])
	daemon.run()
	defer { stop_child(mut daemon) }
	for user, uid_value in {
		owner: uid
		other: other_uid
	} {
		mut result := os.Result{}
		for _ in 0 .. 50 {
			result = capture(['/usr/bin/ssh', ...ssh_args(user), '${user}@127.0.0.1',
				'/bin/busybox id -u'])
			if !result.output.contains('Connection refused') || !daemon.is_alive() { break }
			time.sleep(50 * time.millisecond)
		}
		if result.exit_code != 0 || result.output.trim_space().all_after_last('\n') != uid_value.str() {
			return error('SSH login did not establish ordinary UID ${uid_value}: ${result.output}')
		}
	}
	$if graphical_ssh ? {
		graphical_share(uid)!
	} $else {
		transport_share(uid)!
	}
}

fn transport_share(uid u32) ! {
	os.mkdir(runtime(uid), mode: 0o700)!
	os.chown(runtime(uid), int(uid), int(uid))!
	child := C.fork()
	if child < 0 { return error('could not start the ordinary provider') }
	if child == 0 {
		provider(uid) or {
			report('HWTEST FAIL screen-sharing-ssh ${err}')
			C._exit(1)
		}
		C._exit(0)
	}
	mut reaped := false
	defer {
		if !reaped {
			C.kill(child, C.SIGKILL)
			mut status := i32(0)
			C.waitpid(child, &status, 0)
		}
	}
	wait_path(socket_path(uid), true, sessionipc.monotonic_millis() + 5000)!
	forward_and_view(uid)!
	mut status := i32(0)
	reaped = C.waitpid(child, &status, 0) == child
	if !reaped || status != 0 { return error('provider did not retire successfully') }
}

fn main() {
	$if amd64 {
		serial := C.open(c'/dev/com1', C.O_WRONLY, 0)
		if serial >= 0 {
			C.dup2(serial, 1)
			C.dup2(serial, 2)
			if serial > 2 { C.close(serial) }
		}
	}
	os.setenv('PATH', '/bin:/sbin:/usr/bin:/usr/sbin', true)
	report('HWTEST START screen-sharing-ssh')
	smoke() or {
		report('HWTEST FAIL screen-sharing-ssh ${err}')
		for { C.pause() }
	}
	report('HWTEST PASS screen-sharing-ssh')
	for { C.pause() }
}
