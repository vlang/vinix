// SPDX-License-Identifier: GPL-2.0-or-later
module main

import hwhost
import net
import os
import qmpclient
import time
import x.json2

const screen_width = 1024
const screen_height = 768
const guest_ssh_port = 22242

fn wait_marker(mut child os.Process, state string, marker string) ! {
	deadline := time.sys_mono_now() + 55 * time.second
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

fn greeter(mut monitor qmpclient.Monitor, state string, name string) ! {
	deadline := time.sys_mono_now() + 12 * time.second
	for !hwhost.interrupted() && time.sys_mono_now() < deadline {
		picture := shot(mut monitor, state, name)!
		if picture.width == screen_width && picture.height == screen_height {
			offset := (300 * picture.width + 100) * 3
			// The login panel's blue backdrop is outside any window or text.
			if picture.pixels[offset..offset + 3] == [u8(0x17), 0x22, 0x35] { return }
		}
		time.sleep(350 * time.millisecond)
	}
	return error('greeter did not paint at ${name}')
}

fn drive(mut monitor qmpclient.Monitor, mut child os.Process, state string, viewer string, ssh_port u16) ! {
	wait_marker(mut child, state, 'GRAPHICAL SSH wait for login')!
	greeter(mut monitor, state, '01-greeter')!
	for credential in ['share-owner', 'localtestpass'] {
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
	if viewer != '' {
		external_viewer(mut monitor, mut child, state, viewer, ssh_port)!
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

fn stage_viewer_credentials(state string, stage string, port u16) ! {
	for name in ['host', 'viewer'] {
		hwhost.run_tool(['ssh-keygen', '-q', '-t', 'ed25519', '-N', '', '-f',
			state + '/fixture-' + name], {}, state + '/keygen.log', 10)!
	}
	os.cp(state + '/fixture-host', stage + '/root/graphical-host-key')!
	os.cp(state + '/fixture-host.pub', stage + '/root/graphical-host-key.pub')!
	os.cp(state + '/fixture-viewer.pub', stage + '/root/graphical-viewer-key.pub')!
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

fn external_viewer(mut monitor qmpclient.Monitor, mut child os.Process, state string, executable string, ssh_port u16) ! {
	wait_marker(mut child, state, 'GRAPHICAL SSH invitation ready')!
	serial := os.read_file(state + '/boot/serial.log')!
	uid_text := serial.all_after_last('ordinary desktop ready UID=').all_before('\n').trim_space()
	uid := uid_text.u32()
	if uid < 1000 || uid_text != uid.str() { return error('guest did not report an ordinary desktop UID') }
	remote_socket := '/run/user/${uid}/vinix-session.${uid}/screen-share'
	port := local_port()!
	mut tunnel := hwhost.start_child(['ssh', '-F', '/dev/null', '-n', '-v', '-N',
		'-o', 'BatchMode=yes', '-o', 'ConnectTimeout=5', '-o', 'ExitOnForwardFailure=yes',
		'-o', 'StrictHostKeyChecking=yes', '-o', 'GlobalKnownHostsFile=/dev/null',
		'-o', 'UserKnownHostsFile=${state}/known_hosts', '-o', 'IdentitiesOnly=yes',
		'-o', 'IdentityAgent=none', '-p', ssh_port.str(), '-i', state + '/fixture-viewer',
		'-L', '127.0.0.1:${port}:${remote_socket}', 'share-owner@127.0.0.1'], {}, state + '/host-ssh.log')!
	defer { tunnel.stop() }
	deadline := time.sys_mono_now() + 8 * time.second
	for {
		if tunnel.poll() || hwhost.interrupted() || time.sys_mono_now() >= deadline {
			return error('host SSH could not forward the share; see ${state}/host-ssh.log')
		}
		log := os.read_file(state + '/host-ssh.log') or { '' }
		if log.contains('Authenticated to ') && log.contains('Local forwarding listening on 127.0.0.1 port ${port}') { break }
		time.sleep(20 * time.millisecond)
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
	if os.args.len !in [6, 7] {
		return error('Usage: graphical KERNEL NETWORK_AND_ACCOUNT_ROOT SESSION_SERVICES_ROOT DESKTOP NEW_STATE_DIR [PPMTEST_EXECUTABLE]')
	}
	root := hwhost.find_root(@FILE)!
	host := hwhost.find_host(root, 'aarch64', '')!
	kernel, input, services, desktop, state := os.abs_path(os.args[1]), os.abs_path(os.args[2]), os.abs_path(os.args[3]), os.abs_path(os.args[4]), os.abs_path(os.args[5])
	viewer := if os.args.len == 7 { os.abs_path(os.args[6]) } else { '' }
	if viewer != '' && !os.is_executable(viewer) {
		return error('supply an executable LibVNCClient ppmtest')
	}
	if !os.is_file(kernel) || !os.is_executable(desktop) {
		return error('supply a built AArch64 kernel and desktop executable')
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
	ssh_port := if viewer != '' { local_port()! } else { u16(0) }
	mut guest_flags := ['-enable-globals', '-manualfree', '-d', 'graphical_ssh']
	mut network := ['-nic', 'none']
	defer {
		if viewer != '' {
			os.rm(state + '/fixture-viewer') or {}
			os.rm(state + '/fixture-host') or {}
		}
	}
	if viewer != '' {
		stage_viewer_credentials(state, stage, ssh_port)!
		guest_flags << ['-d', 'external_graphical_ssh']
		network = ['-netdev', 'user,id=shares,restrict=on,hostfwd=tcp:127.0.0.1:${ssh_port}-10.0.2.15:${guest_ssh_port}',
			'-device', 'virtio-net-device,netdev=shares']
	}
	guest := hwhost.build_program_with_flags(host, os.dir(@FILE) + '/guest', state + '/guest',
		'init', ['.'], guest_flags)!
	boot := state + '/boot'
	os.mkdir(boot)!
	archive := hwhost.build_initramfs(guest, 'graphical-ssh', boot, stage)!
	media := hwhost.boot_media(host, kernel, archive, '', boot)!
	socket := state + '/qmp.sock'
	args := ['-machine', 'virt,gic-version=3', '-device', 'ramfb', '-device', 'virtio-keyboard-device',
		'-device', 'virtio-tablet-device', ...host.accelerator(), ...media, '-m', '1024', '-smp',
		'2', '-display', 'none', '-no-reboot', ...network, '-serial',
		'file:' + boot + '/serial.log', '-qmp', 'unix:${socket},server=on,wait=off']
	os.write_file(state + '/qemu-argv.json', json2.encode([host.qemu, ...args]))!
	hwhost.watch_interrupts()
	mut child := os.new_process(host.qemu)
	child.set_args(args)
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
	mut monitor := qmpclient.connect_bounded(socket, u64(time.sys_mono_now() + 170 * time.second),
		hwhost.interrupted)!
	defer { monitor.close() }
	drive(mut monitor, mut child, state, viewer, ssh_port)!
	monitor.command('quit', {})!
	println('HWTEST PASS graphical screen sharing through OpenSSH (aarch64). Evidence in ${state}')
}

fn main() {
	run() or {
		eprintln(err)
		exit(1)
	}
}
