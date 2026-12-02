// SPDX-License-Identifier: GPL-2.0-or-later
module main

import compress.zlib
import desktop.remoteshare
import desktop.sessionipc
import desktop.windowfb
import encoding.binary
import os
import time

#include <fcntl.h>
#include <poll.h>
#include <sys/reboot.h>
#include <sys/socket.h>
#include <sys/wait.h>
#include <unistd.h>

fn C.reboot(int) int
fn C.setgid(u32) int
fn C.setuid(u32) int
fn C.waitpid(int, &i32, int) int

const runtime_base = '/tmp/share-test'
const session_uid = 1000
const socket_path = '/tmp/share-test/vinix-session.1000/screen-share'
const audio_path = '/tmp/share-test/vinix-session.1000/screen-share-audio'
const version = 'RFB 003.008\n'

fn report(line string) {
	$if amd64 {
		// The amd64 graphical console need not duplicate stdout to serial.
		fd := C.open(c'/dev/com1', C.O_WRONLY | C.O_CLOEXEC, 0)
		if fd >= 0 {
			text := line + '\n'
			C.write(fd, text.str, usize(text.len))
			C.close(fd)
			return
		}
	}
	println(line)
}

struct Descriptor {
	fd      i32
	events  i16
	revents i16
}

fn readable(fd int, timeout int) bool {
	mut item := Descriptor{ fd: i32(fd), events: C.POLLIN }
	return C.poll(voidptr(&item), 1, timeout) > 0
}

fn read_bytes(fd int, length int) ![]u8 {
	bytes := []u8{len: length}
	sessionipc.session_read_exact(fd, bytes.data, length, 3000)!
	return bytes
}

fn send_bytes(fd int, bytes []u8) ! {
	if C.write(fd, bytes.data, u32(bytes.len)) != bytes.len {
		return error('test viewer could not send RFB request')
	}
}

fn expect_eof(fd int) ! {
	mut byte := u8(0)
	if !readable(fd, 3000) || C.read(fd, &byte, 1) != 0 {
		return error('test viewer did not observe EOF')
	}
}

fn clipboard_test(mut server remoteshare.Server, viewer_fd int, frame remoteshare.Frame) ! {
	offer := [u8(6), 0, 0, 0, 0, 0, 0, 1, 0xe9]
	send_bytes(viewer_fd, offer)!
	server.tick(frame, false, 240)
	if server.clipboard_phase() != .idle || readable(viewer_fd, 0) {
		return error('viewer initiated a clipboard transfer without local consent')
	}
	if !server.arm_clipboard(250) { return error('local clipboard receive was refused') }
	send_bytes(viewer_fd, offer)!
	server.tick(frame, false, 260)
	text := server.take_clipboard(260) or { return error('accepted text is missing') }
	defer { unsafe { text.free() } }
	if text != 'é' || server.take_clipboard(260) != none {
		return error('clipboard decoding or one-shot receive failed')
	}
	if !server.send_clipboard('ü', 270) { return error('local clipboard send was refused') }
	if server.take_clipboard_send_completed() { return error('queued clipboard was reported complete') }
	server.tick(frame, false, 270)
	if read_bytes(viewer_fd, 9)! != [u8(3), 0, 0, 0, 0, 0, 0, 1, 0xfc] {
		return error('server sent incorrect clipboard text')
	}
	if !server.take_clipboard_send_completed() || server.take_clipboard_send_completed() {
		return error('legacy clipboard write did not complete exactly once')
	}
	if !server.send_clipboard('pending', 280) { return error('second local send was refused') }
	server.revoke_clipboard()
	server.tick(frame, false, 290)
	if readable(viewer_fd, 0) || server.take_clipboard_send_completed() {
		return error('clipboard data was sent or reported complete after revocation')
	}
}

fn extended_packet(kind u8, flags u32, body []u8) []u8 {
	mut wire := []u8{len: 12, cap: 12 + body.len}
	wire[0] = kind
	binary.big_endian_put_u32_at(mut wire, u32(-(body.len + 4)), 4)
	binary.big_endian_put_u32_at(mut wire, flags, 8)
	wire << body
	return wire
}

fn unicode_clipboard_test(mut server remoteshare.Server, viewer_fd int, frame remoteshare.Frame) ! {
	send_bytes(viewer_fd, [u8(2), 0, 0, 1, 0xc0, 0xa1, 0xe5, 0xce])!
	server.tick(frame, false, 300)
	if read_bytes(viewer_fd, 16)! != extended_packet(3, 0x1b000001, [u8(0), 0, 0, 0]) {
		return error('extended clipboard capability negotiation failed')
	}
	text := 'こんにちは Grüß 🌍\r\nΚαλημέρα'
	mut plain := []u8{len: 5 + text.len}
	binary.big_endian_put_u32(mut plain, u32(text.len + 1))
	unsafe { vmemcpy(&plain[4], text.str, text.len) }
	provide := extended_packet(6, 0x10000001, zlib.compress(plain)!)
	notify := extended_packet(6, 0x08000001, [])
	send_bytes(viewer_fd, notify)!
	send_bytes(viewer_fd, provide)!
	server.tick(frame, false, 310)
	if server.clipboard_phase() != .idle || readable(viewer_fd, 0) {
		return error('extended clipboard accepted viewer data without consent')
	}
	if !server.arm_clipboard(320) { return error('could not arm extended clipboard') }
	server.tick(frame, false, 320)
	request := extended_packet(3, 0x02000001, [])
	if read_bytes(viewer_fd, request.len)! != request {
		return error('extended clipboard did not request the announced text')
	}
	if server.take_clipboard_send_completed() { return error('request was reported as sent text') }
	send_bytes(viewer_fd, provide)!
	server.tick(frame, false, 330)
	copy := server.take_clipboard(330) or { return error('extended clipboard did not receive text') }
	defer { unsafe { copy.free() } }
	if copy != 'こんにちは Grüß 🌍\nΚαλημέρα' || server.take_clipboard(331) != none {
		return error('extended clipboard altered Unicode or repeated a transfer')
	}
	if !server.send_clipboard(copy, 340) { return error('could not send the Unicode clipboard') }
	server.tick(frame, false, 340)
	header := read_bytes(viewer_fd, 8)!
	length := -int(i32(binary.big_endian_u32_at(header, 4)))
	if header[0] != 3 || length < 4 || length > 10 * 1024 {
		return error('invalid outgoing extended clipboard header')
	}
	message := read_bytes(viewer_fd, length)!
	if binary.big_endian_u32_at(message, 0) != u32(0x10000001)
		|| zlib.decompress(message[4..])! != plain || readable(viewer_fd, 0) {
		return error('outgoing extended clipboard text disagrees with the expected wire form')
	}
	if !server.take_clipboard_send_completed() || server.take_clipboard_send_completed() {
		return error('extended clipboard write did not complete exactly once')
	}
	if !server.send_clipboard('discard π', 350) { return error('could not stage Unicode revocation') }
	server.revoke_control()
	server.tick(frame, false, 360)
	if readable(viewer_fd, 0) { return error('revoked extended clipboard payload was sent') }

	send_bytes(viewer_fd, extended_packet(6, 0x1b000001, [u8(0), 0, 0, 0]))!
	server.tick(frame, false, 370)
	if !server.arm_clipboard(380) || !server.send_clipboard('discard π', 380) {
		return error('could not prepare consent in both directions')
	}
	server.tick(frame, false, 380)
	server.tick(frame, false, 390)
	announcement := extended_packet(3, 0x08000001, [])
	if read_bytes(viewer_fd, request.len)! != request
		|| read_bytes(viewer_fd, announcement.len)! != announcement || !server.clipboard_send_pending() {
		return error('outgoing clipboard did not wait for the viewer')
	}
	server.cancel_clipboard_send()
	send_bytes(viewer_fd, extended_packet(6, 0x02000001, []))!
	send_bytes(viewer_fd, provide)!
	send_bytes(viewer_fd, [u8(3), 0, 0, 0, 0, 0, 0, 1, 0, 1])!
	server.tick(frame, false, 420)
	if server.clipboard_send_pending() || server.take_clipboard_send_completed() || server.phase() != .sharing
		|| read_bytes(viewer_fd, 20)![16..] != [u8(0x56), 0x34, 0x12, 0] || readable(viewer_fd, 0) {
		return error('canceling clipboard send leaked text or ended the picture')
	}
	received := server.take_clipboard(420) or { return error('outgoing cancellation discarded the inbound transfer') }
	defer { unsafe { received.free() } }
	if received != copy { return error('inbound text changed during outgoing cancellation') }
}

fn submit_clip(mut server remoteshare.Server, frame remoteshare.Frame, fd int, frames int, level int) ! {
	mut pcm := []u8{len: frames * 4}
	defer { unsafe { pcm.free() } }
	for index in 0 .. frames {
		value := u16(i16(if index % 100 < 50 { level } else { -level }))
		at := index * 4
		binary.little_endian_put_u16_at(mut pcm, value, at)
		binary.little_endian_put_u16_at(mut pcm, value, at + 2)
	}
	send_bytes(fd, 'POST /audio HTTP/1.0\r\nContent-Length: ${pcm.len}\r\n\r\n'.bytes())!
	for at := 0; at < pcm.len; at += 4000 {
		send_bytes(fd, pcm[at..at + 4000])!
		server.tick(frame, false, sessionipc.monotonic_millis())
	}
}

fn audio_test(mut server remoteshare.Server, ready_pipe int, frame remoteshare.Frame) ! {
	if os.exists(audio_path) { return error('audio endpoint was open without consent') }
	if !server.arm_audio(sessionipc.monotonic_millis()) { return error('audio consent was refused') }
	if C.write(ready_pipe, c'2', 1) != 1 || !readable(server.audio_poll_fd(), 3000) {
		return error('foreign audio sender did not arrive')
	}
	server.tick(frame, false, sessionipc.monotonic_millis())
	if server.audio_phase() != .waiting || !os.exists(audio_path) {
		return error('foreign UID consumed the clip consent')
	}
	mut canceled := windowfb.connect(audio_path)!
	defer { canceled.close() }
	send_bytes(canceled.fd, 'POST /audio HTTP/1.0\r\nContent-Length: 8\r\n\r\n1234'.bytes())!
	server.tick(frame, false, sessionipc.monotonic_millis())
	server.revoke_control()
	if server.audio_phase() != .idle || os.exists(audio_path) {
		return error('audio consent survived revocation')
	}
	expect_eof(canceled.fd)!
	if !server.arm_audio(sessionipc.monotonic_millis()) { return error('second audio consent was refused') }
	mut interrupted := windowfb.connect(audio_path)!
	submit_clip(mut server, frame, interrupted.fd, 48_000, 13000)!
	if server.audio_phase() != .playing { return error('complete clip did not start a playback worker') }
	time.sleep(20 * time.millisecond)
	interrupted.close()
	server.tick(frame, false, sessionipc.monotonic_millis())
	if server.audio_phase() != .failed || os.exists(audio_path) {
		return error('audio upload disconnect left an active playback grant')
	}
	if server.take_audio_playback_completed() { return error('interrupted clip reported completion') }
	cleanup := sessionipc.monotonic_millis() + 3000
	for sessionipc.monotonic_millis() < cleanup && !os.exists(audio_path) {
		server.tick(frame, false, sessionipc.monotonic_millis())
		if server.arm_audio(sessionipc.monotonic_millis()) { break }
		time.sleep(2 * time.millisecond)
	}
	if !os.exists(audio_path) { return error('disconnected sender left an audio worker running') }
	mut sender := windowfb.connect(audio_path)!
	defer { sender.close() }
	submit_clip(mut server, frame, sender.fd, 12_000, 7000)!
	if server.take_audio_playback_completed() { return error('audio upload reported playback before drain') }
	deadline := sessionipc.monotonic_millis() + 8000
	mut completions := 0
	for sessionipc.monotonic_millis() < deadline && server.audio_phase() in [.waiting, .playing]! {
		server.tick(frame, false, sessionipc.monotonic_millis())
		if server.take_audio_playback_completed() { completions++ }
		time.sleep(2 * time.millisecond)
	}
	if server.audio_phase() != .complete || os.exists(audio_path) {
		return error('audio output did not complete (${server.audio_phase()})')
	}
	if read_bytes(sender.fd, 12)!.bytestr() != 'HTTP/1.0 204' {
		return error('sender did not receive playback acknowledgement')
	}
	server.tick(frame, false, sessionipc.monotonic_millis())
	if completions != 1 || server.take_audio_playback_completed() {
		return error('completed clip did not report exactly one playback completion')
	}
}

fn session_test(ready_pipe int) ! {
	os.write_file('/proc/self/loginuid', '${session_uid}\n')!
	os.write_file('/proc/sys/kernel/seat_session', os.read_file('/proc/self/sessionid')!)!
	if C.setgid(session_uid) != 0 || C.setuid(session_uid) != 0 || C.geteuid() != session_uid {
		return error('fixture could not enter the ordinary desktop account')
	}
	os.setenv('VINIX_SESSION_RUNTIME', runtime_base, true)
	mut server := remoteshare.Server{}
	defer { server.stop() }
	server.invite(100)!
	if C.write(ready_pipe, c'1', 1) != 1 { return error('cannot signal ready') }
	if !readable(server.input_fd(), 3000) { return error('foreign viewer did not arrive') }
	server.tick(remoteshare.Frame{}, false, 110)
	if server.phase() != .waiting { return error('foreign UID reached the consent prompt') }

	mut viewer := windowfb.connect(socket_path)!
	defer { viewer.close() }
	server.tick(remoteshare.Frame{}, false, 120)
	if server.phase() != .consent || os.exists(socket_path) {
		return error('same-account viewer did not receive its one-shot consent prompt')
	}
	if readable(viewer.fd, 0) { return error('viewer received data before consent') }
	pixels := [u32(0x123456)]!
	frame := remoteshare.Frame{ pixels: unsafe { &pixels[0] }, width: 1, height: 1, stride: 1 }
	if !server.approve_with_access(frame, 130, .control) { return error('local control approval failed') }
	server.tick(frame, true, 140)
	if read_bytes(viewer.fd, version.len)!.bytestr() != version {
		return error('server version mismatch')
	}
	send_bytes(viewer.fd, version.bytes())!
	server.tick(frame, false, 150)
	server.tick(frame, false, 160)
	if read_bytes(viewer.fd, 2)! != [u8(1), 1] { return error('RFB security offer mismatch') }
	send_bytes(viewer.fd, [u8(1)])!
	server.tick(frame, false, 170)
	server.tick(frame, false, 180)
	if read_bytes(viewer.fd, 4)! != [u8(0), 0, 0, 0] { return error('RFB authorization failed') }
	send_bytes(viewer.fd, [u8(1)])!
	server.tick(frame, false, 190)
	server.tick(frame, false, 200)
	init := read_bytes(viewer.fd, 44)!
	if init[..4] != [u8(0), 1, 0, 1] || init[24..].bytestr() != 'Vinix Screen Sharing' {
		return error('RFB initialization failed')
	}
	send_bytes(viewer.fd, [u8(3), 0, 0, 0, 0, 0, 0, 1, 0, 1])!
	server.tick(frame, true, 210)
	if read_bytes(viewer.fd, 20)![16..] != [u8(0x56), 0x34, 0x12, 0] {
		return error('shared pixels differ from the composed frame')
	}
	send_bytes(viewer.fd, [u8(4), 1, 0, 0, 0, 0, 0, 97, 5, 1, 0, 0, 0, 0])!
	server.tick(frame, false, 220)
	key := server.take_input() or { return error('approved keyboard input was dropped') }
	click := server.take_input() or { return error('approved pointer input was dropped') }
	if key != remoteshare.InputEvent{ kind: .key, key: 97, down: true }
		|| click != remoteshare.InputEvent{ kind: .pointer, buttons: 1 } {
		return error('approved input differs from the RFB messages')
	}
	server.revoke_control()
	send_bytes(viewer.fd, [u8(4), 1, 0, 0, 0, 0, 0, 98])!
	server.tick(frame, false, 230)
	if server.input_pending() || server.controlling() || server.phase() != .sharing {
		return error('revoking control failed to preserve view-only sharing')
	}
	clipboard_test(mut server, viewer.fd, frame)!
	unicode_clipboard_test(mut server, viewer.fd, frame)!
	audio_test(mut server, ready_pipe, frame)!
	server.stop()
	expect_eof(viewer.fd)!
}

fn guest() ! {
	os.mkdir(runtime_base)!
	os.chown(runtime_base, session_uid, session_uid)!
	os.chmod(runtime_base, 0o700)!
	mut pipe := os.pipe()!
	defer { pipe.close() }
	child := C.fork()
	if child < 0 { return error('cannot fork ordinary account fixture') }
	if child == 0 {
		session_test(pipe.write_fd) or {
			report('HWTEST FAIL screen-sharing ${err.msg()}')
			C._exit(1)
		}
		C._exit(0)
	}
	if !readable(pipe.read_fd, 3000) {
		return error('ordinary account listener did not become ready')
	}
	// UID 0 can reach the test socket despite its pathname mode. The Unix
	// credential gate must still refuse this different account.
	mut foreign := windowfb.connect(socket_path)!
	defer { foreign.close() }
	expect_eof(foreign.fd)!
	// Consume the invitation signal and wait for the separately armed clip.
	mut stage := u8(0)
	if C.read(pipe.read_fd, &stage, 1) != 1 || stage != `1` || !readable(pipe.read_fd, 3000)
		|| C.read(pipe.read_fd, &stage, 1) != 1 || stage != `2` {
		return error('ordinary account did not arm the audio endpoint')
	}
	mut foreign_audio := windowfb.connect(audio_path)!
	defer { foreign_audio.close() }
	expect_eof(foreign_audio.fd)!
	mut status := i32(0)
	if C.waitpid(child, &status, 0) != child || status != 0 {
		return error('ordinary-account sharing test failed')
	}
	report('HWTEST STEP screen-sharing clipboard send canceled')
	report('HWTEST STEP screen-sharing clipboard writes completed once')
	report('HWTEST STEP screen-sharing audio played and revoked')
}

fn main() {
	report('HWTEST START screen-sharing')
	guest() or {
		report('HWTEST FAIL screen-sharing ${err.msg()}')
		C.reboot(0x4321fedc)
		return
	}
	report('HWTEST PASS screen-sharing')
	C.reboot(0x4321fedc)
}
