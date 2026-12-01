// SPDX-License-Identifier: GPL-2.0-or-later
module main

import desktop.remoteshare
import desktop.sessionipc
import desktop.windowfb
import os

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
	server.tick(frame, false, 270)
	if read_bytes(viewer_fd, 9)! != [u8(3), 0, 0, 0, 0, 0, 0, 1, 0xfc] {
		return error('server sent incorrect clipboard text')
	}
	if !server.send_clipboard('pending', 280) { return error('second local send was refused') }
	server.revoke_clipboard()
	server.tick(frame, false, 290)
	if readable(viewer_fd, 0) { return error('clipboard data was sent after revocation') }
}

fn session_test(ready_pipe int) ! {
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
	mut status := i32(0)
	if C.waitpid(child, &status, 0) != child || status != 0 {
		return error('ordinary-account sharing test failed')
	}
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
