// SPDX-License-Identifier: GPL-2.0-or-later
// QEMU guest init. Exercise the player with a red video that libmpv must
// decode and paint into the shared framebuffer through surfaceless EGL.
module main

import desktop.windowfb
import os
import time

#include <sys/reboot.h>

fn C.reboot(i32) i32

// Loading Mesa and painting its first frame can take tens of seconds under TCG.
const window_timeout_ms = 60_000

fn send(mut connection windowfb.Connection, kind windowfb.Kind, x int, y int, value int, text string) ! {
	message := windowfb.message(kind, x, y, value, text)!
	connection.send(&message)!
}

fn receive(mut connection windowfb.Connection, mut message windowfb.Message) ! {
	for !connection.receive(&message)! {
		if !connection.wait(window_timeout_ms)! { return error('no message from Vendetta') }
	}
}

fn wait_for_video(mut connection windowfb.Connection, surface &windowfb.Surface, generation int) ! {
	mut message := windowfb.Message{}
	for _ in 0 .. 60 {
		receive(mut connection, mut message)!
		if message.kind != .present { continue }
		if message.value != generation {
			return error('Vendetta presented the wrong buffer generation')
		}
		pixel := unsafe { surface.back[(surface.height / 2) * surface.width + surface.width / 2] }
		send(mut connection, .frame_done, 0, 0, generation, '')!
		if pixel & 0x00ff0000 >= 0x00900000 && pixel & 0x0000ffff < 0x00003030 { return }
	}
	return error('Vendetta did not paint the decoded red frame')
}

fn accept_player(mut listener windowfb.Listener, mut player os.Process) !&windowfb.Connection {
	deadline := time.ticks() + window_timeout_ms
	for player.is_alive() && time.ticks() < deadline {
		if client := listener.accept() { return client }
		time.sleep(20 * time.millisecond)
	}
	return error('Vendetta did not connect to the framebuffer socket')
}

fn check() ! {
	os.unsetenv('DISPLAY')
	os.unsetenv('WAYLAND_DISPLAY')
	if os.exists('/usr/bin/Xvfb') || os.exists('/usr/bin/Xorg') {
		return error('expected an image without an X server')
	}
	for directory in ['/run', '/tmp', '/root'] { os.mkdir_all(directory)! }
	os.setenv('HOME', '/root', true)
	os.setenv('VINIX_SESSION_RUNTIME', '/run/vendetta-test', true)
	path := windowfb.socket_path()
	os.mkdir_all(os.dir(path))!
	os.chmod(os.dir(path), 0o700)!
	mut listener := windowfb.listen(path)!
	defer { listener.close() }
	clip := '/tmp/solid.y4m'
	// One 16x16 YUV420 frame in red, repeated at 10 fps for six seconds.
	frame_data := 'FRAME\n' + '\x51'.repeat(256) + '\x5a'.repeat(64) + '\xf0'.repeat(64)
	os.write_file(clip, 'YUV4MPEG2 W16 H16 F10:1 Ip A1:1 C420jpeg\n' + frame_data.repeat(60))!
	mut player := os.new_process('/usr/bin/vendetta')
	player.set_args(['--ao=null', clip])
	player.run()
	defer {
		if player.is_alive() { player.signal_kill() }
		player.wait()
		player.close()
	}
	mut connection := accept_player(mut listener, mut player)!
	defer { connection.close() }
	mut message := windowfb.Message{}
	receive(mut connection, mut message)!
	if message.kind != .create || message.text() != 'Vendetta' {
		return error('unexpected window request')
	}
	frame := os.dir(path) + '/frame'
	mut surface := windowfb.create_surface(frame, int(message.x), int(message.y))!
	defer { surface.close() }
	send(mut connection, .created, surface.width, surface.height, surface.stride, frame)!
	// The compositor sends these as soon as it attaches a new window.
	send(mut connection, .configure, surface.width, surface.height, 0, '')!
	send(mut connection, .focus, 0, 0, 1, '')!
	wait_for_video(mut connection, &surface, 0)!
	// Vendetta's F shortcut should make a native maximize request. This
	// also proves that the compositor's physical key packet reaches ui2.
	send(mut connection, .keys, 0, 0, 0, '\x1b[102;1:1;102u')!
	for {
		receive(mut connection, mut message)!
		if message.kind == .set_maximized && message.value == 1 { break }
		if message.kind == .present { send(mut connection, .frame_done, 0, 0, 0, '')! }
	}
	resized := os.dir(path) + '/resized'
	mut replacement := windowfb.create_surface(resized, 640, 480)!
	defer { replacement.close() }
	send(mut connection, .configure, 640, 480, 1, resized)!
	for {
		receive(mut connection, mut message)!
		if message.kind == .buffer_ack && message.value == 1 { break }
		if message.kind == .present { send(mut connection, .frame_done, 0, 0, 0, '')! }
	}
	wait_for_video(mut connection, &replacement, 1)!
	send(mut connection, .close, 0, 0, 0, '')!
	deadline := time.ticks() + 45_000
	for player.is_alive() && time.ticks() < deadline { time.sleep(20 * time.millisecond) }
	if player.is_alive() { return error('Vendetta did not close') }
	player.wait()
	if player.code != 0 { return error('Vendetta exited with status ${player.code}') }
}

fn main() {
	check() or {
		eprintln('VENDETTA NATIVE FAIL: ${err}')
		C.reboot(C.RB_POWER_OFF)
		return
	}
	println('VENDETTA NATIVE PASS: video, keyboard input and resize without an X server')
	C.reboot(C.RB_POWER_OFF)
}
