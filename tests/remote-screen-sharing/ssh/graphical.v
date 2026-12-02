// SPDX-License-Identifier: GPL-2.0-or-later
module main

import hwhost
import io
import net
import os
import qmpclient
import time
import x.json2

const screen_width = 1024
const screen_height = 768
const guest_ssh_port = 22242
const audio_frames = 12_000
const lock_clip_frames = 96_000
const lock_prefix_frames = 72_000
const approved_level = 7_000
const denied_level = 13_000
const lock_prefix_level = 9_000
const lock_tail_level = 16_000
const login_marker = 'GRAPHICAL SSH wait for login'

enum Transfer {
	none_
	audio
	file
}

fn wait_marker(mut child os.Process, state string, marker string) ! {
	// UEFI, initramfs decompression and both SSH logins can take minutes on
	// an emulated x86-64 CPU before the guest starts its greeter.
	timeout := if marker == login_marker { 240 * time.second } else { 55 * time.second }
	deadline := time.sys_mono_now() + timeout
	for child.is_alive() && !hwhost.interrupted() && time.sys_mono_now() < deadline {
		serial := os.read_file(state + '/boot/serial.log') or { '' }
		if serial.contains('HWTEST FAIL ') {
			return error(serial.all_after_last('HWTEST FAIL ').trim_space())
		}
		if serial.contains(marker) { return }
		time.sleep(75 * time.millisecond)
	}
	return error('guest did not report ${marker}; see ${state}/boot/serial.log')
}

fn key(mut monitor qmpclient.Monitor, names []string) ! {
	codes := names.map(json2.Any({
		'type': json2.Any('qcode')
		'data': json2.Any(it)
	}))
	monitor.command('send-key', {
		'keys':      json2.Any(codes)
		'hold-time': json2.Any(90)
	})!
	time.sleep(200 * time.millisecond)
}

fn click(mut monitor qmpclient.Monitor, x int, y int) ! {
	monitor.command('input-send-event', {
		'events': json2.Any([
			json2.Any({
				'type': json2.Any('abs')
				'data': json2.Any({
					'axis':  json2.Any('x')
					'value': json2.Any(x * 32767 / screen_width)
				})
			}),
			json2.Any({
				'type': json2.Any('abs')
				'data': json2.Any({
					'axis':  json2.Any('y')
					'value': json2.Any(y * 32767 / screen_height)
				})
			}),
		])
	})!
	time.sleep(350 * time.millisecond)
	for down in [true, false] {
		monitor.command('input-send-event', {
			'events': json2.Any([json2.Any({
				'type': json2.Any('btn')
				'data': json2.Any({
					'down':   json2.Any(down)
					'button': json2.Any('left')
				})
			})])
		})!
		time.sleep(350 * time.millisecond)
	}
}

fn shot(mut monitor qmpclient.Monitor, state string, name string) !hwhost.Picture {
	path := state + '/' + name + '.ppm'
	monitor.command('screendump', {
		'filename': json2.Any(path)
	})!
	return hwhost.read_picture(os.read_bytes(path)!)!
}

enum Greeter {
	manual
	picker
}

fn greeter(mut monitor qmpclient.Monitor, state string, name string) !Greeter {
	deadline := time.sys_mono_now() + 12 * time.second
	for !hwhost.interrupted() && time.sys_mono_now() < deadline {
		picture := shot(mut monitor, state, name)!
		if picture.width == screen_width && picture.height == screen_height {
			offset := (300 * picture.width + 100) * 3
			// The login panel's blue backdrop is outside any window or text.
			if picture.pixels[offset..offset + 3] == [u8(0x17), 0x22, 0x35] { return .manual }
			if picture.pixels[300..303] == [u8(0x29), 0x3d, 0x5a] { return .picker }
		}
		time.sleep(350 * time.millisecond)
	}
	return error('greeter did not paint at ${name}')
}

fn drive(mut monitor qmpclient.Monitor, mut child os.Process, state string, viewer string, ssh_port u16, transfer Transfer) ! {
	wait_marker(mut child, state, login_marker)!
	login := greeter(mut monitor, state, '01-greeter')!
	// The test creates the session owner first. The picker focuses that
	// account's password field, while the older greeter starts with its name.
	credentials := if login == .picker { ['localtestpass'] } else { ['share-owner', 'localtestpass'] }
	for credential in credentials {
		for letter in credential.bytes() {
			key(mut monitor, [if letter == `-` { 'minus' } else { [letter].bytestr() }])!
		}
		key(mut monitor, [if credential == 'share-owner' { 'tab' } else { 'ret' }])!
	}
	wait_marker(mut child, state, 'GRAPHICAL SSH ordinary desktop ready')!
	time.sleep(700 * time.millisecond)
	// Default 1024×768 desktop: the hidden icons arrow, Capture, Screen
	// sharing, then Invite. Only the local tablet touches these buttons.
	click(mut monitor, 842, 752)!
	click(mut monitor, 832, 687)!
	click(mut monitor, 842, 706)!
	shot(mut monitor, state, '02-invitation')!
	click(mut monitor, 842, 702)!
	if viewer != '' || transfer != .none_ {
		external_viewer(mut monitor, mut child, state, viewer, ssh_port, transfer)!
		greeter(mut monitor, state, '05-locked')!
		return
	}
	wait_marker(mut child, state, 'GRAPHICAL SSH viewer waiting for local consent')!
	time.sleep(600 * time.millisecond)
	shot(mut monitor, state, '03-local-consent')!
	click(mut monitor, 792, 630)!
	wait_marker(mut child, state, 'GRAPHICAL SSH real framebuffer received')!
	shot(mut monitor, state, '04-live-sharing')!
	key(mut monitor, ['meta_l', 'l'])!
	wait_marker(mut child, state, 'GRAPHICAL SSH lock retired the active seat and viewer')!
	wait_marker(mut child, state, 'HWTEST PASS screen-sharing-ssh')!
	greeter(mut monitor, state, '05-locked')!
}

fn local_port() !u16 {
	mut listener := net.listen_tcp(.ip, '127.0.0.1:0', net.ListenOptions{})!
	defer { listener.close() or {} }
	address := listener.addr()!
	return address.port()
}

fn stage_viewer_credentials(state string, stage string, port u16, second_account bool) ! {
	mut names := ['host', 'viewer']
	if second_account { names << 'other' }
	for name in names {
		hwhost.run_tool(['ssh-keygen', '-q', '-t', 'ed25519', '-N', '', '-f',
			state + '/fixture-' + name], {}, state + '/keygen.log', 10)!
	}
	os.cp(state + '/fixture-host', stage + '/root/graphical-host-key')!
	os.cp(state + '/fixture-host.pub', stage + '/root/graphical-host-key.pub')!
	os.cp(state + '/fixture-viewer.pub', stage + '/root/graphical-viewer-key.pub')!
	if second_account {
		os.cp(state + '/fixture-other.pub', stage + '/root/graphical-other-key.pub')!
	}
	os.chmod(stage + '/root/graphical-host-key', 0o600)!
	public_key := os.read_file(state + '/fixture-host.pub')!.trim_space()
	os.write_file(state + '/known_hosts', '[127.0.0.1]:${port} ${public_key}\n')!
}

fn start_viewer(executable string, port u16, state string) !hwhost.Child {
	previous := os.getwd()
	os.chdir(state)!
	defer { os.chdir(previous) or {} }
	return hwhost.start_child([executable, '-encodings', 'raw', '127.0.0.1:${port}'], {},
		state + '/viewer.log')
}

fn viewer_frame(mut viewer hwhost.Child, state string) !hwhost.Picture {
	deadline := time.sys_mono_now() + 3 * time.second
	for !viewer.poll() && !hwhost.interrupted() && time.sys_mono_now() < deadline {
		if data := os.read_bytes(state + '/framebuffer.ppm') {
			picture := hwhost.read_picture(data) or {
				time.sleep(30 * time.millisecond)
				continue
			}
			return picture
		}
		time.sleep(30 * time.millisecond)
	}
	return error('third-party viewer did not capture the desktop; see ${state}/viewer.log')
}

fn count_matching_pixels(remote hwhost.Picture, local hwhost.Picture) !int {
	if remote.width != 640 || remote.height != 480 || remote.lit == 0
		|| local.width != screen_width || local.height != screen_height {
		return error('unexpected framebuffer geometry or blank output')
	}
	mut matches := 0
	for y in 0 .. remote.height {
		source_y := y * local.height / remote.height
		for x in 0 .. remote.width {
			local_at := (source_y * local.width + x * local.width / remote.width) * 3
			remote_at := (y * remote.width + x) * 3
			if remote.pixels[remote_at..remote_at + 3] == local.pixels[local_at..local_at + 3] {
				matches++
			}
		}
	}
	if matches * 100 < remote.width * remote.height * 95 {
		return error('only ${matches} viewer pixels matched the local desktop')
	}
	return matches
}

fn start_ssh_forward(state string, port u16, key_name string, user string, forward string, ready string, log_path string) !hwhost.Child {
	mut tunnel := hwhost.start_child(['ssh', '-F', '/dev/null', '-n', '-v', '-N',
		'-o', 'BatchMode=yes', '-o', 'ConnectTimeout=15', '-o', 'ExitOnForwardFailure=yes',
		'-o', 'StrictHostKeyChecking=yes', '-o', 'GlobalKnownHostsFile=/dev/null',
		'-o', 'UserKnownHostsFile=${state}/known_hosts', '-o', 'IdentitiesOnly=yes',
		'-o', 'IdentityAgent=none', '-p', port.str(), '-i', '${state}/fixture-${key_name}',
		'-L', forward, '${user}@127.0.0.1'], {}, log_path)!
	// Give the guest's authenticated forwarding setup time to finish under TCG.
	deadline := time.sys_mono_now() + 25 * time.second
	for !tunnel.poll() && !hwhost.interrupted() && time.sys_mono_now() < deadline {
		log := os.read_file(log_path) or { '' }
		if log.contains('Authenticated to ') && log.contains(ready) { return tunnel }
		time.sleep(20 * time.millisecond)
	}
	tunnel.stop()
	return error('host SSH did not establish forwarding; see ${log_path}')
}

fn write_audio_clip(path string, frames int, prefix int, prefix_level int, tail_level int) ! {
	mut pcm := []u8{len: frames * 4}
	for frame in 0 .. frames {
		level := if frame < prefix { prefix_level } else { tail_level }
		sample := u16(if frame / 60 % 2 == 0 { level } else { -level })
		for channel in 0 .. 2 {
			offset := frame * 4 + channel * 2
			pcm[offset] = u8(sample)
			pcm[offset + 1] = u8(sample >> 8)
		}
	}
	os.write_file_array(path, pcm)!
}

fn transfer_command(socket string, endpoint string, source string) []string {
	return ['curl', '-q', '--fail', '--silent', '--http1.0', '--max-time', '5',
		'--noproxy', '*', '--unix-socket', socket, '--header', 'Expect:', '--data-binary',
		'@' + source, '--output', '/dev/null', '--write-out', '%{http_code}\n',
		'http://localhost/' + endpoint]
}

fn post_transfer(socket string, endpoint string, source string, log string) ! {
	hwhost.run_tool(transfer_command(socket, endpoint, source), {}, log, 7)!
}

fn wait_audio_before_lock(mut upload hwhost.Child, state string) !int {
	deadline := time.sys_mono_now() + 3 * time.second
	for !upload.poll() && !hwhost.interrupted() && time.sys_mono_now() < deadline {
		data := os.read_bytes(state + '/viewer.wav') or { return err }
		if recording := hwhost.read_recording(data) {
			audible := recording.frames_at(lock_prefix_level)
			if audible >= 256 {
				if audible > lock_prefix_frames / 2 || recording.frames_at(lock_tail_level) != 0 {
					return error('too much of the clip played before the local lock')
				}
				if !upload.poll() { return audible }
				break
			}
		}
		time.sleep(10 * time.millisecond)
	}
	return error('did not observe the new clip playing before the upload ended')
}

fn transfer_refused(state string, name string, endpoint string, source string, socket string, remote_socket string, ssh_log string, reason string) ! {
	serial := '${state}/boot/serial.log'
	serial_before := os.read_file(serial)!.len
	ssh_before := os.read_file(ssh_log)!.len
	log := '${state}/${name}.log'
	post_transfer(socket, endpoint, source, log) or {
		ssh := os.read_file(ssh_log)!
		guest := os.read_file(serial)!
		// OpenSSH reports only a generic stream-local connect failure to the
		// client. Its guest log identifies the actual socket and errno.
		if os.read_file(log)!.trim_space() == '000'
			&& ssh[ssh_before..].contains('open failed: connect failed:')
			&& guest[serial_before..].contains('connect to ${remote_socket} port -2 failed: ${reason}') {
			return
		}
		return error('${name}: expected SSH to reject the channel with ${reason}; see ${ssh_log} and ${log}')
	}
	return error('${name}: denied upload reached the ${endpoint} endpoint')
}

fn external_audio(mut monitor qmpclient.Monitor, mut child os.Process, state string, port u16, remote_socket string) ! {
	owner_socket := '${state}/audio-owner.sock'
	other_socket := '${state}/audio-other.sock'
	owner_log := '${state}/audio-owner-ssh.log'
	other_log := '${state}/audio-other-ssh.log'
	audio_socket := remote_socket + '-audio'
	mut owner := start_ssh_forward(state, port, 'viewer', 'share-owner', '${owner_socket}:${audio_socket}',
		'Local forwarding listening on path ${owner_socket}', owner_log)!
	defer { owner.stop() }
	mut other := start_ssh_forward(state, port, 'other', 'share-other', '${other_socket}:${audio_socket}',
		'Local forwarding listening on path ${other_socket}', other_log)!
	defer { other.stop() }
	approved_clip := '${state}/approved.pcm'
	denied_clip := '${state}/denied.pcm'
	write_audio_clip(approved_clip, audio_frames, audio_frames, approved_level, approved_level)!
	write_audio_clip(denied_clip, audio_frames, audio_frames, denied_level, denied_level)!
	transfer_refused(state, 'audio-before-consent', 'audio', denied_clip, owner_socket, audio_socket, owner_log, 'No such file or directory')!
	// Open the red share badge and click the audio button above Stop sharing.
	click(mut monitor, 792, 752)!
	shot(mut monitor, state, '04a-audio-panel')!
	click(mut monitor, 792, 666)!
	wait_marker(mut child, state, 'GRAPHICAL SSH local audio consent opened')!
	shot(mut monitor, state, '04b-audio-consent')!
	transfer_refused(state, 'audio-wrong-uid', 'audio', denied_clip, other_socket, audio_socket, other_log, 'Permission denied')!
	approved_log := '${state}/audio-approved.log'
	post_transfer(owner_socket, 'audio', approved_clip, approved_log)!
	if os.read_file(approved_log)!.trim_space() != '204' {
		return error('audio upload did not return HTTP 204 after playback')
	}
	wait_marker(mut child, state, 'GRAPHICAL SSH one-shot audio socket consumed')!
	transfer_refused(state, 'audio-replayed', 'audio', denied_clip, owner_socket, audio_socket, owner_log, 'No such file or directory')!
	click(mut monitor, 792, 666)!
	wait_marker(mut child, state, 'GRAPHICAL SSH local audio consent opened again')!
	lock_clip := '${state}/lock-canceled.pcm'
	write_audio_clip(lock_clip, lock_clip_frames, lock_prefix_frames, lock_prefix_level, lock_tail_level)!
	interrupted_log := '${state}/audio-interrupted.log'
	mut interrupted := hwhost.start_child(transfer_command(owner_socket, 'audio', lock_clip),
		{}, interrupted_log)!
	defer { interrupted.stop() }
	audible := wait_audio_before_lock(mut interrupted, state)!
	key(mut monitor, ['meta_l', 'l'])!
	wait_marker(mut child, state, 'GRAPHICAL SSH lock retired outstanding audio consent')!
	wait_marker(mut child, state, 'GRAPHICAL SSH completed clip recorded once and locked clip omitted')!
	deadline := time.sys_mono_now() + 2 * time.second
	for !interrupted.poll() && !hwhost.interrupted() && time.sys_mono_now() < deadline {
		time.sleep(10 * time.millisecond)
	}
	// Curl code 52 means EOF without a response. Its five-second deadline
	// cannot substitute for revocation, and HTTP 204 means playback completed.
	if !interrupted.poll() || interrupted.exit_code() != 52
		|| os.read_file(interrupted_log)!.trim_space() != '000' {
		return error('locking did not close the in-flight audio upload without success')
	}
	transfer_refused(state, 'audio-after-lock', 'audio', denied_clip, owner_socket, audio_socket, owner_log, 'No such file or directory')!
	if owner.poll() || other.poll() {
		return error('SSH audio forwarding disconnected during the lock check')
	}
	os.write_file('${state}/host-audio-check.log', 'Owner upload rejected before local consent\nWrong UID rejected while consent was active\nOwner received HTTP 204 after playback\nReplay rejected after one-shot consent\nLocal lock interrupted an active clip after observing ${audible} of its frames, returned EOF without success, and kept SSH connected\n')!
}

fn shot_ready_file(mut monitor qmpclient.Monitor, state string, name string) ! {
	deadline := time.sys_mono_now() + 5 * time.second
	for !hwhost.interrupted() && time.sys_mono_now() < deadline {
		picture := shot(mut monitor, state, name)!
		if picture.width == screen_width && picture.height == screen_height {
			// The ready phase adds Save received file and moves Offer a file up.
			// Sample both button backgrounds away from the labels and cursor.
			offer := (528 * picture.width + 670) * 3
			save := (565 * picture.width + 670) * 3
			background := [u8(0xe7), 0xed, 0xf6]
			if picture.pixels[offer..offer + 3] == background
				&& picture.pixels[save..save + 3] == background { return }
		}
		time.sleep(150 * time.millisecond)
	}
	return error('desktop did not paint the pending file controls at ${name}')
}

fn external_file(mut monitor qmpclient.Monitor, mut child os.Process, state string, port u16, remote_socket string) ! {
	owner_socket := '${state}/file-owner.sock'
	other_socket := '${state}/file-other.sock'
	owner_log := '${state}/file-owner-ssh.log'
	other_log := '${state}/file-other-ssh.log'
	upload_socket := remote_socket + '-upload'
	mut owner := start_ssh_forward(state, port, 'viewer', 'share-owner', '${owner_socket}:${upload_socket}',
		'Local forwarding listening on path ${owner_socket}', owner_log)!
	defer { owner.stop() }
	mut other := start_ssh_forward(state, port, 'other', 'share-other', '${other_socket}:${upload_socket}',
		'Local forwarding listening on path ${other_socket}', other_log)!
	defer { other.stop() }
	approved := '${state}/approved.bin'
	pending := '${state}/pending.bin'
	os.write_file(approved, '\x00graphical transfer\xff\n')!
	os.write_file(pending, 'second upload awaiting a local save\x00')!
	transfer_refused(state, 'file-before-consent', 'file', pending, owner_socket, upload_socket, owner_log, 'No such file or directory')!
	// The flyout is bottom-aligned. Its status and cancel rows move the
	// receive and save buttons as the upload advances through its phases.
	click(mut monitor, 792, 752)!
	shot(mut monitor, state, '04a-file-panel')!
	click(mut monitor, 792, 630)!
	wait_marker(mut child, state, 'GRAPHICAL SSH local file consent opened')!
	shot(mut monitor, state, '04b-file-consent')!
	transfer_refused(state, 'file-wrong-uid', 'file', pending, other_socket, upload_socket, other_log, 'Permission denied')!
	accepted := '${state}/file-approved.log'
	post_transfer(owner_socket, 'file', approved, accepted)!
	if os.read_file(accepted)!.trim_space() != '204' {
		return error('file upload did not return HTTP 204')
	}
	wait_marker(mut child, state, 'GRAPHICAL SSH file socket consumed with no local save')!
	transfer_refused(state, 'file-replayed', 'file', pending, owner_socket, upload_socket, owner_log, 'No such file or directory')!
	shot_ready_file(mut monitor, state, '04c-file-awaiting-save')!
	click(mut monitor, 792, 564)!
	shot(mut monitor, state, '04d-file-picker')!
	for code in ['o', 'l', 'd', 'ret'] {
		key(mut monitor, [code])!
	}
	shot(mut monitor, state, '04e-file-occupied')!
	for code in ['backspace', 'backspace', 'backspace', 'n', 'e', 'w', 'ret'] {
		key(mut monitor, [code])!
	}
	wait_marker(mut child, state, 'GRAPHICAL SSH local picker preserved the existing file and saved exact owner-only bytes')!
	shot(mut monitor, state, '04f-file-saved')!
	click(mut monitor, 792, 600)!
	wait_marker(mut child, state, 'GRAPHICAL SSH local file consent opened again')!
	second := '${state}/file-second.log'
	post_transfer(owner_socket, 'file', pending, second)!
	if os.read_file(second)!.trim_space() != '204' {
		return error('second file upload did not return HTTP 204')
	}
	wait_marker(mut child, state, 'GRAPHICAL SSH second upload awaiting a local save')!
	shot_ready_file(mut monitor, state, '04g-file-pending-lock')!
	key(mut monitor, ['meta_l', 'l'])!
	wait_marker(mut child, state, 'GRAPHICAL SSH lock retired the share with the second upload unsaved')!
	transfer_refused(state, 'file-after-lock', 'file', pending, owner_socket, upload_socket, owner_log, 'No such file or directory')!
	if owner.poll() || other.poll() {
		return error('SSH file forwarding disconnected during the lock check')
	}
	os.write_file('${state}/host-file-check.log', 'Owner upload rejected before local consent\nWrong UID rejected while consent was active\nOne-shot upload accepted with HTTP 204 and replay refused\nLocal picker preserved the existing file and saved exact owner-only bytes\nLocal lock retired the pending upload while SSH stayed connected\n')!
}

fn check_audio_recording(state string) ! {
	recording := hwhost.read_recording(os.read_bytes('${state}/viewer.wav')!)!
	approved := recording.frames_at(approved_level)
	denied := recording.frames_at(denied_level)
	canceled_prefix := recording.frames_at(lock_prefix_level)
	canceled_tail := recording.frames_at(lock_tail_level)
	if recording.rate != 48_000 || recording.channels != 2 || approved < 11_500
		|| approved > audio_frames || denied != 0 || canceled_prefix < 256
		|| canceled_prefix >= lock_prefix_frames || canceled_tail != 0 {
		return error('recorded ${recording.rate} Hz, ${recording.channels} channels, ${approved} completed frames, ${denied} denied frames, ${canceled_prefix} canceled prefix frames and ${canceled_tail} canceled tail frames')
	}
	os.write_file('${state}/host-audio-recording.log', '${recording.rate} Hz stereo, ${approved} completed frames, ${denied} denied frames, ${canceled_prefix} canceled prefix frames and ${canceled_tail} canceled tail frames\n')!
}

fn expect_rfb(mut viewer net.TcpConn, expected []u8) ! {
	mut received := []u8{len: expected.len}
	io.read_full(mut viewer, mut received)!
	if received != expected { return error('unexpected RFB response from the desktop') }
}

// Keep one real RFB session throughout consent, transfer and revocation.
// The upstream ppmtest example exits after about five seconds on its own.
fn drive_transfer_viewer(mut monitor qmpclient.Monitor, mut child os.Process, state string, ssh_port u16, rfb_port u16, remote_socket string, transfer Transfer) ! {
	mut viewer := net.dial_tcp('127.0.0.1:${rfb_port}')!
	defer { viewer.close() or {} }
	wait_marker(mut child, state, 'GRAPHICAL SSH viewer waiting for local consent')!
	mut byte := []u8{len: 1}
	viewer.set_read_deadline(time.now().add(300 * time.millisecond))
	if _ := viewer.read(mut byte) {
		return error('RFB started before the local approval click')
	} else {
		if err.code() != net.err_timed_out_code { return err }
	}
	shot(mut monitor, state, '03-local-consent')!
	click(mut monitor, 792, 630)!
	viewer.set_read_deadline(time.now().add(5 * time.second))
	version := 'RFB 003.008\n'
	expect_rfb(mut viewer, version.bytes())!
	viewer.write_string(version)!
	expect_rfb(mut viewer, [u8(1), 1])!
	viewer.write([u8(1)])!
	expect_rfb(mut viewer, [u8(0), 0, 0, 0])!
	viewer.write([u8(1)])!
	expect_rfb(mut viewer, [u8(2), 128, 1, 224, 32, 24, 0, 1, 0, 255, 0, 255, 0, 255, 16, 8, 0,
		0, 0, 0, 0, 0, 0, 20])!
	expect_rfb(mut viewer, 'Vinix Screen Sharing'.bytes())!
	viewer.write([u8(3), 0, 0, 0, 0, 0, 0, 16, 0, 16])!
	expect_rfb(mut viewer, [u8(0), 0, 0, 1, 0, 0, 0, 0, 0, 16, 0, 16, 0, 0, 0, 0])!
	mut pixels := []u8{len: 16 * 16 * 4}
	io.read_full(mut viewer, mut pixels)!
	if pixels.all(it == 0) { return error('RFB returned a blank desktop region') }
	shot(mut monitor, state, '04-live-sharing')!
	match transfer {
		.audio { external_audio(mut monitor, mut child, state, ssh_port, remote_socket)! }
		.file { external_file(mut monitor, mut child, state, ssh_port, remote_socket)! }
		.none_ { return error('missing graphical transfer mode') }
	}
	viewer.set_read_deadline(time.now().add(3 * time.second))
	if _ := viewer.read(mut byte) {
		return error('viewer received RFB data after local lock')
	} else {
		if err !is io.Eof { return err }
	}
	os.write_file('${state}/host-viewer-check.log', 'Viewer waited for consent\nViewer received a nonblank 16 × 16 region\nViewer reported EOF after local lock\n')!
}

fn external_viewer(mut monitor qmpclient.Monitor, mut child os.Process, state string, executable string, ssh_port u16, transfer Transfer) ! {
	wait_marker(mut child, state, 'GRAPHICAL SSH invitation ready')!
	serial := os.read_file(state + '/boot/serial.log')!
	uid_text := serial.all_after_last('ordinary desktop ready UID=').all_before('\n').trim_space()
	uid := uid_text.u32()
	if uid < 1000 || uid_text != uid.str() { return error('guest did not report an ordinary desktop UID') }
	remote_socket := '/run/user/${uid}/vinix-session.${uid}/screen-share'
	port := local_port()!
	mut tunnel := start_ssh_forward(state, ssh_port, 'viewer', 'share-owner', '127.0.0.1:${port}:${remote_socket}',
		'Local forwarding listening on 127.0.0.1 port ${port}', '${state}/host-ssh.log')!
	defer { tunnel.stop() }
	if transfer != .none_ {
		drive_transfer_viewer(mut monitor, mut child, state, ssh_port, port, remote_socket, transfer)!
		wait_marker(mut child, state, 'GRAPHICAL SSH lock retired the active seat and invitation')!
		wait_marker(mut child, state, 'HWTEST PASS screen-sharing-ssh')!
		if tunnel.poll() { return error('RFB forwarding disconnected during the lock check') }
		return
	}
	mut viewer := start_viewer(executable, port, state)!
	defer { viewer.stop() }
	wait_marker(mut child, state, 'GRAPHICAL SSH viewer waiting for local consent')!
	time.sleep(300 * time.millisecond)
	log := os.read_file(state + '/viewer.log')!
	if viewer.poll() || log.contains('VNC server supports protocol version')
		|| os.exists(state + '/framebuffer.ppm') {
		return error('viewer did not remain waiting for local approval')
	}
	shot(mut monitor, state, '03-local-consent')!
	click(mut monitor, 792, 630)!
	frame := viewer_frame(mut viewer, state)!
	local := shot(mut monitor, state, '04-live-sharing')!
	matches := count_matching_pixels(frame, local)!
	key(mut monitor, ['meta_l', 'l'])!
	wait_marker(mut child, state, 'GRAPHICAL SSH lock retired the active seat and invitation')!
	wait_marker(mut child, state, 'HWTEST PASS screen-sharing-ssh')!
	exit_deadline := time.sys_mono_now() + 3 * time.second
	for !viewer.poll() && !hwhost.interrupted() && time.sys_mono_now() < exit_deadline {
		time.sleep(30 * time.millisecond)
	}
	if !viewer.poll() || viewer.exit_code() != 0 || tunnel.poll()
		|| !os.read_file(state + '/viewer.log')!.contains('VNC server closed connection') {
		return error('third-party viewer did not report the share closed while SSH stayed connected')
	}
	os.write_file(state + '/host-viewer-check.log', 'Viewer waited for consent\n${matches} of ${frame.width * frame.height} pixels matched\nViewer reported EOF after local lock\n')!
}

fn run() ! {
	explicit_arch := os.args.len > 1 && os.args[1] in ['aarch64', 'x86_64']
	arch := if explicit_arch { os.args[1] } else { 'aarch64' }
	args := os.args[if explicit_arch { 2 } else { 1 }..]
	if args.len !in [5, 6] {
		return error('Usage: graphical [aarch64|x86_64] KERNEL NETWORK_AND_ACCOUNT_ROOT SESSION_SERVICES_ROOT DESKTOP NEW_STATE_DIR [PPMTEST_EXECUTABLE | --audio | --file]')
	}
	root := hwhost.find_root(@FILE)!
	host := hwhost.find_host(root, arch, '')!
	kernel, input, services, desktop, state := os.abs_path(args[0]), os.abs_path(args[1]), os.abs_path(args[2]), os.abs_path(args[3]), os.abs_path(args[4])
	transfer := match if args.len == 6 { args[5] } else { '' } {
		'--audio' { Transfer.audio }
		'--file' { Transfer.file }
		else { Transfer.none_ }
	}
	viewer := if args.len == 6 && transfer == .none_ { os.abs_path(args[5]) } else { '' }
	external := viewer != '' || transfer != .none_
	if viewer != '' && !os.is_executable(viewer) {
		return error('supply an executable LibVNCClient ppmtest')
	}
	if !os.is_file(kernel) || !os.is_executable(desktop) {
		return error('supply a built ${arch} kernel and desktop executable')
	}
	for file in ['/bin/busybox', '/usr/bin/ssh', '/usr/bin/ssh-keygen', '/usr/sbin/sshd',
		'/usr/bin/vinix-auth', '/usr/sbin/vinix-account'] {
		if !os.is_executable(input + file) { return error('missing network fixture input ${file}') }
	}
	extra_services := ['vinix-session', 'vinix-authd', 'vinix-system']
	for name in extra_services {
		if !os.is_executable(services + '/usr/sbin/' + name) {
			return error('missing session fixture input ${name}')
		}
	}
	os.mkdir(state, mode: 0o700)!
	stage := state + '/stage'
	os.mkdir(stage)!
	hwhost.run_tool(['cp', '-Rp', input + '/.', stage], {}, state + '/stage.log', 120)!
	if os.is_link(stage + '/sbin/init') || os.exists(stage + '/sbin/init') {
		os.rm(stage + '/sbin/init')!
	}
	os.chmod(stage + '/etc/shadow', 0o600)!
	for name in extra_services {
		os.cp(services + '/usr/sbin/' + name, stage + '/usr/sbin/' + name)!
	}
	os.cp(desktop, stage + '/usr/bin/vinix-desktop')!
	os.chmod(stage + '/usr/bin/vinix-desktop', 0o755)!
	ssh_port := if external { local_port()! } else { u16(0) }
	mut guest_flags := ['-enable-globals', '-manualfree', '-d', 'graphical_ssh']
	mut network := ['-nic', 'none']
	defer {
		if external {
			os.rm(state + '/fixture-viewer') or {}
			os.rm(state + '/fixture-host') or {}
			if transfer != .none_ { os.rm(state + '/fixture-other') or {} }
		}
	}
	if external {
		stage_viewer_credentials(state, stage, ssh_port, transfer != .none_)!
		guest_flags << ['-d', 'external_graphical_ssh']
		nic := if arch == 'aarch64' { 'virtio-net-device' } else { 'e1000' }
		network = ['-netdev', 'user,id=shares,restrict=on,hostfwd=tcp:127.0.0.1:${ssh_port}-10.0.2.15:${guest_ssh_port}',
			'-device', '${nic},netdev=shares']
	}
	if transfer != .none_ { guest_flags << ['-d', 'graphical_ssh_transfer'] }
	if transfer == .file { guest_flags << ['-d', 'graphical_ssh_file'] }
	mut sound := []string{}
	if transfer == .audio {
		guest_flags << ['-d', 'graphical_ssh_audio']
		sound << ['-audiodev', 'wav,id=shareaudio,path=${state}/viewer.wav,out.frequency=48000']
		sound << if arch == 'aarch64' {
			['-device', 'virtio-sound-device,audiodev=shareaudio,streams=1']
		} else {
			['-device', 'intel-hda', '-device', 'hda-output,audiodev=shareaudio,mixer=off']
		}
	}
	guest := hwhost.build_program_with_flags(host, os.dir(@FILE) + '/guest', state + '/guest',
		'init', ['.'], guest_flags)!
	boot := state + '/boot'
	os.mkdir(boot)!
	archive := hwhost.build_initramfs(guest, 'graphical-ssh', boot, stage)!
	media := hwhost.boot_media(host, kernel, archive, '', boot)!
	socket := state + '/qmp.sock'
	display := if arch == 'aarch64' {
		['-machine', 'virt,gic-version=3', '-device', 'ramfb', '-device', 'virtio-keyboard-device',
			'-device', 'virtio-tablet-device']
	} else {
		['-machine', 'q35,smm=off', '-vga', 'std', '-device', 'qemu-xhci,id=gui-input',
			'-device', 'usb-kbd,bus=gui-input.0', '-device', 'usb-tablet,bus=gui-input.0']
	}
	qemu_args := [...display, ...host.accelerator(), ...media, '-m', '1024', '-smp',
		'2', '-display', 'none', '-no-reboot', ...network, ...sound, '-serial',
		'file:' + boot + '/serial.log', '-qmp', 'unix:${socket},server=on,wait=off']
	os.write_file(state + '/qemu-argv.json', json2.encode([host.qemu, ...qemu_args]))!
	hwhost.watch_interrupts()
	mut child := os.new_process(host.qemu)
	child.set_args(qemu_args)
	child.set_redirect_stdio_merged()
	child.run()
	defer {
		if child.is_alive() { child.signal_term() }
		child.wait()
		os.write_file(state + '/qemu.log', child.stdout_slurp()) or {}
		child.close()
	}
	deadline := time.sys_mono_now() + 20 * time.second
	for !os.exists(socket) && child.is_alive() && !hwhost.interrupted()
		&& time.sys_mono_now() < deadline {
		time.sleep(50 * time.millisecond)
	}
	mut monitor := qmpclient.connect_bounded(socket, u64(time.sys_mono_now() + 420 * time.second),
		hwhost.interrupted)!
	defer { monitor.close() }
	drive(mut monitor, mut child, state, viewer, ssh_port, transfer)!
	monitor.command('quit', {})!
	if transfer == .audio {
		child.wait()
		check_audio_recording(state)!
	}
	println('HWTEST PASS graphical screen sharing through OpenSSH (${arch}). Evidence in ${state}')
}

fn main() {
	run() or {
		eprintln(err)
		exit(1)
	}
}
