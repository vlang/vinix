// SPDX-License-Identifier: GPL-2.0-or-later
module main

import desktop.sessionipc
import net
import os

fn configure_graphical_password() ! {
	// The fixture creates disposable credentials. Use the same work factor as
	// the account suite so CPU emulation does not dominate the login checks.
	os.mkdir_all('/etc/vinix')!
	os.write_file('/etc/vinix/auth.conf', 'scrypt_ln = 10\n')!
	password := work + '/local-password'
	os.write_file(password, 'localtestpass\n')!
	defer { os.rm(password) or {} }
	mut account := os.new_process('/usr/sbin/vinix-account')
	defer { account.close() }
	account.set_args(['passwd', owner])
	account.set_stdin_path(password)
	account.run()
	account.wait()
	if account.code != 0 { return error('guest could not configure the graphical password') }
}

fn read_desktop_frame(mut viewer net.TcpConn) ! {
	version := []u8{len: rfb_version.len}
	sessionipc.session_read_exact(viewer.sock.handle, version.data, version.len, 27000)!
	if version.bytestr() != rfb_version { return error('unexpected RFB version') }
	viewer.write_string(rfb_version)!
	expected(viewer, [u8(1), 1])!
	viewer.write([u8(1)])!
	expected(viewer, [u8(0), 0, 0, 0])!
	viewer.write([u8(1)])!
	header := receive(viewer, 24)!
	width := int(header[0]) * 256 + int(header[1])
	height := int(header[2]) * 256 + int(header[3])
	if width < 16 || width > 640 || height < 16 || height > 480 || header[4] != 32
		|| header[20..] != [u8(0), 0, 0, 20] {
		return error('unexpected desktop framebuffer geometry or format')
	}
	expected(viewer, 'Vinix Screen Sharing'.bytes())!
	viewer.write([u8(3), 0, 0, 0, 0, 0, 0, 16, 0, 16])!
	frame := receive(viewer, 16)!
	if frame[..4] != [u8(0), 0, 0, 1] || frame[4..8] != [u8(0), 0, 0, 0]
		|| frame[12..] != [u8(0), 0, 0, 0] {
		return error('unexpected raw framebuffer rectangle')
	}
	rectangle_width := int(frame[8]) * 256 + int(frame[9])
	rectangle_height := int(frame[10]) * 256 + int(frame[11])
	if rectangle_width < 16 || rectangle_width > width || rectangle_height < 16
		|| rectangle_height > height {
		return error('unexpected framebuffer rectangle bounds')
	}
	pixels := receive(viewer, rectangle_width * rectangle_height * 4)!
	if pixels.all(it == 0) { return error('compositor framebuffer was blank') }
}

fn graphical_audio(path string, active string) ! {
	audio := path + '-audio'
	if os.exists(audio) { return error('audio socket existed before the local consent action') }
	wait_path(audio, true, sessionipc.monotonic_millis() + 20000)!
	report('GRAPHICAL SSH local audio consent opened')
	wait_path(audio, false, sessionipc.monotonic_millis() + 15000)!
	report('GRAPHICAL SSH one-shot audio socket consumed')
	wait_path(audio, true, sessionipc.monotonic_millis() + 10000)!
	report('GRAPHICAL SSH local audio consent opened again')
	wait_path(active, false, sessionipc.monotonic_millis() + 10000)!
	wait_path(audio, false, sessionipc.monotonic_millis() + 3000)!
	report('GRAPHICAL SSH lock retired outstanding audio consent')
}

fn graphical_file(path string, active string, uid u32) ! {
	upload := path + '-upload'
	home := '/home/${owner}'
	occupied := home + '/old'
	saved := home + '/new'
	os.write_file(occupied, file_fixture)!
	os.chown(occupied, int(uid), int(uid))!
	os.chmod(occupied, 0o600)!
	if os.exists(upload) { return error('upload socket existed before local file consent') }
	wait_path(upload, true, sessionipc.monotonic_millis() + 20000)!
	report('GRAPHICAL SSH local file consent opened')
	wait_path(upload, false, sessionipc.monotonic_millis() + 15000)!
	if os.exists(saved) { return error('remote file was saved before local picker approval') }
	report('GRAPHICAL SSH file socket consumed with no local save')
	wait_path(saved, true, sessionipc.monotonic_millis() + 20000)!
	stat := os.stat(saved)!
	payload := '\x00graphical transfer\xff\n'
	if os.read_file(saved)! != payload || os.read_file(occupied)! != file_fixture
		|| stat.uid != uid || stat.mode & 0o777 != 0o600 {
		return error('local picker changed the upload bytes, ownership, mode or existing file')
	}
	report('GRAPHICAL SSH local picker preserved the existing file and saved exact owner-only bytes')
	wait_path(upload, true, sessionipc.monotonic_millis() + 10000)!
	report('GRAPHICAL SSH local file consent opened again')
	wait_path(upload, false, sessionipc.monotonic_millis() + 10000)!
	report('GRAPHICAL SSH second upload awaiting a local save')
	wait_path(active, false, sessionipc.monotonic_millis() + 10000)!
	if os.exists(upload) || os.read_file(saved)! != payload || os.read_file(occupied)! != file_fixture {
		return error('lock left the upload available or changed the owner’s files')
	}
	report('GRAPHICAL SSH lock retired the share with the second upload unsaved')
}

fn graphical_share(uid u32) ! {
	configure_graphical_password()!
	// The QEMU runner owns cleanup. Terminating the live session manager
	// in PID 1 would switch off the machine before the locked screen is read.
	mut manager := os.new_process('/usr/sbin/vinix-session')
	manager.set_args(['graphical', '--desktop', '/usr/bin/vinix-desktop'])
	report('GRAPHICAL SSH wait for login')
	manager.run()
	wait_path(runtime(uid) + '/vinix-desktop-ready', true, sessionipc.monotonic_millis() + 45000)!
	active := '/run/vinix/session/active'
	if os.read_file(active)!.trim_space() != uid.str() || !manager.is_alive() {
		return error('ordinary desktop did not establish an active seat')
	}
	report('GRAPHICAL SSH ordinary desktop ready UID=${uid}')
	path := socket_path(uid)
	wait_path(path, true, sessionipc.monotonic_millis() + 20000)!
	$if external_graphical_ssh ? {
		report('GRAPHICAL SSH invitation ready')
		wait_path(path, false, sessionipc.monotonic_millis() + 10000)!
		report('GRAPHICAL SSH viewer waiting for local consent')
		$if graphical_ssh_audio ? {
			graphical_audio(path, active)!
		} $else $if graphical_ssh_file ? {
			graphical_file(path, active, uid)!
		} $else {
			wait_path(active, false, sessionipc.monotonic_millis() + 15000)!
		}
		if os.exists(path) || !manager.is_alive() {
			return error('local lock did not leave a live manager and retired invitation')
		}
		report('GRAPHICAL SSH lock retired the active seat and invitation')
		return
	}
	mut tunnel := start_forward(owner, 22244, path)
	defer { stop_child(mut tunnel) }
	mut viewer := connect_viewer(mut tunnel, 22244)!
	defer { viewer.close() or {} }
	wait_path(path, false, sessionipc.monotonic_millis() + 5000)!
	if readable(viewer.sock.handle, 300) { return error('RFB data arrived before local approval') }
	report('GRAPHICAL SSH viewer waiting for local consent')
	read_desktop_frame(mut viewer)!
	report('GRAPHICAL SSH real framebuffer received')
	wait_path(active, false, sessionipc.monotonic_millis() + 20000)!
	disconnected(viewer)!
	if os.exists(path) || !manager.is_alive() {
		return error('local lock did not leave a live manager and retired invitation')
	}
	report('GRAPHICAL SSH lock retired the active seat and viewer')
}
