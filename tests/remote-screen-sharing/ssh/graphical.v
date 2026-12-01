// SPDX-License-Identifier: GPL-2.0-or-later
module main

import hwhost
import os
import qmpclient
import time
import x.json2

const screen_width = 1024
const screen_height = 768

fn wait_marker(mut child os.Process, state string, marker string) ! {
	deadline := time.sys_mono_now() + 55 * time.second
	for child.is_alive() && time.sys_mono_now() < deadline {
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
	for time.sys_mono_now() < deadline {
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

fn drive(mut monitor qmpclient.Monitor, mut child os.Process, state string) ! {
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

fn run() ! {
	if os.args.len != 6 {
		return error('Usage: graphical KERNEL NETWORK_AND_ACCOUNT_ROOT SESSION_SERVICES_ROOT DESKTOP NEW_STATE_DIR')
	}
	root := hwhost.find_root(@FILE)!
	host := hwhost.find_host(root, 'aarch64', '')!
	kernel, input, services, desktop, state := os.abs_path(os.args[1]), os.abs_path(os.args[2]), os.abs_path(os.args[3]), os.abs_path(os.args[4]), os.abs_path(os.args[5])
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
	guest := hwhost.build_program_with_flags(host, os.dir(@FILE) + '/guest', state + '/guest',
		'init', ['.'], ['-enable-globals', '-manualfree', '-d', 'graphical_ssh'])!
	boot := state + '/boot'
	os.mkdir(boot)!
	archive := hwhost.build_initramfs(guest, 'graphical-ssh', boot, stage)!
	media := hwhost.boot_media(host, kernel, archive, '', boot)!
	socket := state + '/qmp.sock'
	args := ['-machine', 'virt,gic-version=3', '-device', 'ramfb', '-device', 'virtio-keyboard-device',
		'-device', 'virtio-tablet-device', ...host.accelerator(), ...media, '-m', '1024', '-smp',
		'2', '-display', 'none', '-no-reboot', '-nic', 'none', '-serial',
		'file:' + boot + '/serial.log', '-qmp', 'unix:${socket},server=on,wait=off']
	os.write_file(state + '/qemu-argv.json', json2.encode([host.qemu, ...args]))!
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
	for !os.exists(socket) && child.is_alive() && time.sys_mono_now() < deadline {
		time.sleep(50 * time.millisecond)
	}
	mut monitor := qmpclient.connect_bounded(socket, u64(time.sys_mono_now() + 170 * time.second), unsafe { nil })!
	defer { monitor.close() }
	drive(mut monitor, mut child, state)!
	monitor.command('quit', {})!
	println('HWTEST PASS graphical screen sharing through OpenSSH (aarch64). Evidence in ${state}')
}

fn main() {
	run() or {
		eprintln(err)
		exit(1)
	}
}
