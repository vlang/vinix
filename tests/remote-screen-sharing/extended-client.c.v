// SPDX-License-Identifier: GPL-2.0-or-later
module main

import desktop.remoteshare
import desktop.sessionipc
import desktop.windowfb
import os
import time

#include <rfb/rfbclient.h>
#flag -lz

@[typedef]
struct C.rfbClient {
mut:
	sock            i32
	GotXCutTextUTF8 voidptr
}

fn C.rfbGetClient(int, int, int) &C.rfbClient
fn C.rfbClientCleanup(&C.rfbClient)
fn C.InitialiseRFBConnection(&C.rfbClient) bool
fn C.SetFormatAndEncodings(&C.rfbClient) bool
fn C.SendClientCutTextUTF8(&C.rfbClient, &char, int) bool
fn C.HandleRFBServerMessage(&C.rfbClient) bool

const viewer_text = 'Здравствуйте 🌍\r\nשלום'
const local_text = '你好 🚀'

__global received_text = false

fn receive_text(_ &C.rfbClient, bytes &char, length i32) {
	if length == local_text.len + 1 {
		text := unsafe { tos(&u8(bytes), length - 1) }
		unsafe { received_text = text == local_text && bytes[length - 1] == 0 }
	}
}

fn viewer(path string, negotiated chan bool, armed chan bool) ! {
	mut connection := C.rfbGetClient(8, 3, 4)
	if connection == unsafe { nil } { return error('LibVNCClient could not initialize') }
	defer { C.rfbClientCleanup(connection) }
	mut peer := windowfb.connect(path)!
	connection.sock = i32(peer.fd)
	peer.fd = -1
	unsafe { free(peer) }
	// LibVNCClient declares a const char input. The callback only reads it.
	connection.GotXCutTextUTF8 = voidptr(receive_text)
	if connection.sock < 0 || !C.InitialiseRFBConnection(connection)
		|| !C.SetFormatAndEncodings(connection) || !C.HandleRFBServerMessage(connection) {
		return error('LibVNCClient handshake or Extended Clipboard negotiation failed')
	}
	negotiated <- true
	_ = <-armed
	if !C.SendClientCutTextUTF8(connection, &char(viewer_text.str), viewer_text.len) {
		return error('LibVNCClient could not send UTF-8')
	}
	for _ in 0 .. 4 {
		if !C.HandleRFBServerMessage(connection) { break }
		if unsafe { received_text } { return }
	}
	return error('LibVNCClient did not receive the expected UTF-8 bytes')
}

fn run() ! {
	base := os.join_path(os.temp_dir(), 'rfb-u8-${os.getpid()}')
	os.mkdir(base, mode: 0o700)!
	defer { os.rmdir_all(base) or {} }
	os.setenv('VINIX_SESSION_RUNTIME', base, true)
	mut server := remoteshare.Server{}
	defer { server.stop() }
	start := time.sys_mono_now() / time.millisecond
	server.invite(start)!
	path := sessionipc.session_runtime_directory() + '/screen-share'
	negotiated := chan bool{cap: 1}
	armed := chan bool{cap: 1}
	client := spawn viewer(path, negotiated, armed)
	pixels := [u32(0)]!
	frame := remoteshare.Frame{ pixels: unsafe { &pixels[0] }, width: 1, height: 1, stride: 1 }
	mut sent := false
	for {
		now := time.sys_mono_now() / time.millisecond
		if now - start > 5000 { return error('LibVNCClient exchange timed out') }
		server.tick(frame, false, now)
		if server.phase() == .consent && !server.approve(frame, now) {
			return error('could not approve the local viewer')
		}
		select {
			_ := <-negotiated {
				if !server.arm_clipboard(now) { return error('could not consent to receive') }
				armed <- true
			}
			else {}
		}
		if text := server.take_clipboard(now) {
			if text != 'Здравствуйте 🌍\nשלום' || !server.send_clipboard(local_text, now) {
				return error('Unicode clipboard round trip disagreed with expected text')
			}
			sent = true
		}
		if sent && server.phase() == .off { break }
		time.sleep(2 * time.millisecond)
	}
	client.wait()!
}

fn main() {
	run() or {
		eprintln(err.msg())
		exit(1)
	}
	println('LibVNCClient Unicode clipboard round trip passed')
}
