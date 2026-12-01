// SPDX-License-Identifier: GPL-2.0-or-later
module main

import os

#include <dlfcn.h>
#include <errno.h>
#include <fcntl.h>
#include <signal.h>
#include <sys/socket.h>
#include <sys/wait.h>
#include <unistd.h>

fn C.dlopen(&char, int) voidptr
fn C.dlsym(voidptr, &char) voidptr
fn C.dlclose(voidptr) int
fn C.dlerror() &char
fn C.pipe(&i32) int
fn C.socketpair(i32, i32, i32, &i32) i32
fn C.fcntl(int, int, ...) int
fn C.fork() int
fn C.getpid() int
fn C.kill(int, int) int
fn C.waitpid(int, &i32, int) int
fn C._exit(int)

type StatusChannel = fn () i32

type StatusWriter = fn (i32, i32, i32)
type HealthPoll = fn (voidptr, i32) bool

const status_env = 'VINIX_X11_STATUS_FD'
const health_env = 'VINIX_X11_HEALTH_FD'

// The generated bridge fixture resolves XSync to this test implementation.
// Its Display pointer carries a local counter that records round trips.
@[export: 'XSync']
fn record_round_trip(counter &i32, discard i32) i32 {
	assert discard == 0
	unsafe { *counter = *counter + 1 }
	return 1
}

fn check_channel(channel StatusChannel, writer StatusWriter) ! {
	mut pipe := [2]i32{}
	if C.pipe(unsafe { &pipe[0] }) != 0 { return os.error_posix() }
	defer { C.close(pipe[1]) }
	owner_pid := i32(C.getpid())
	mut reading := true
	defer { if reading { C.close(pipe[0]) } }
	for fd in pipe {
		flags := C.fcntl(fd, C.F_GETFL)
		assert flags >= 0 && C.fcntl(fd, C.F_SETFL, flags | C.O_NONBLOCK) == 0
	}
	for denied in ['-1', '1', pipe[0].str(), '99999999999'] {
		assert os.setenv(status_env, denied, true) == 0
		result := channel()
		assert result == -1 && os.getenv(status_env) == '', 'accepted invalid status channel ${denied} as ${result}'
	}
	os.setenv(status_env, pipe[1].str(), true)
	assert channel() == pipe[1] && os.getenv(status_env) == ''
	assert C.fcntl(pipe[1], C.F_GETFD) & C.FD_CLOEXEC != 0
	mut record := [2]i32{}
	writer(pipe[1], owner_pid, 0)
	assert C.read(pipe[0], unsafe { &record[0] }, sizeof(record)) < 0 && C.errno == C.EAGAIN

	for expected in [9 << 8, C.SIGTERM] {
		pid := C.fork()
		if pid == 0 {
			if expected == C.SIGTERM { C.kill(C.getpid(), C.SIGTERM) }
			C._exit(9)
		}
		if pid < 0 { return os.error_posix() }
		mut status := i32(0)
		assert C.waitpid(pid, unsafe { &status }, 0) == pid && status == expected
		writer(pipe[1], i32(pid), status)
		assert C.read(pipe[0], unsafe { &record[0] }, sizeof(record)) == int(sizeof(record))
		assert record == [i32(pid), status]!
	}
	C.close(pipe[0])
	reading = false
	writer(pipe[1], owner_pid, 9 << 8)
}

fn check_health(channel StatusChannel, poll HealthPoll) ! {
	mut sockets := [2]i32{}
	if C.socketpair(C.AF_UNIX, C.SOCK_STREAM, 0, unsafe { &sockets[0] }) != 0 {
		return os.error_posix()
	}
	mut peer_open := true
	defer {
		if peer_open { C.close(sockets[0]) }
		C.close(sockets[1])
	}
	assert os.setenv(health_env, sockets[1].str(), true) == 0
	assert channel() == -1 && os.getenv(health_env) == '', 'accepted a blocking probe channel'
	for fd in sockets {
		flags := C.fcntl(fd, C.F_GETFL)
		assert flags >= 0 && C.fcntl(fd, C.F_SETFL, flags | C.O_NONBLOCK) == 0
	}
	assert os.setenv(health_env, sockets[1].str(), true) == 0
	assert channel() == sockets[1] && os.getenv(health_env) == ''
	assert C.fcntl(sockets[1], C.F_GETFD) & C.FD_CLOEXEC != 0
	mut round_trips := i32(0)
	mut reply := u8(0)
	assert poll(unsafe { &round_trips }, sockets[1]) && round_trips == 0
	assert C.read(sockets[0], unsafe { &reply }, 1) < 0 && C.errno == C.EAGAIN
	assert C.write(sockets[0], c'P', 1) == 1
	assert poll(unsafe { &round_trips }, sockets[1]) && round_trips == 1
	assert C.read(sockets[0], unsafe { &reply }, 1) == 1 && reply == `A`
	assert C.write(sockets[0], c'?', 1) == 1
	assert !poll(unsafe { &round_trips }, sockets[1]) && round_trips == 1
	assert C.write(sockets[0], c'P', 1) == 1
	C.close(sockets[0])
	peer_open = false
	assert !poll(unsafe { &round_trips }, sockets[1]) && round_trips == 2
}

fn check() ! {
	if os.args.len != 2 { return error('usage: status-check GENERATED_HOST_LIBRARY') }
	library := C.dlopen(os.args[1].str, C.RTLD_LAZY | C.RTLD_LOCAL)
	if library == unsafe { nil } {
		message := unsafe { cstring_to_vstring(C.dlerror()) }
		return error('cannot open the generated bridge library: ' + message)
	}
	defer { C.dlclose(library) }
	channel := C.dlsym(library, c'winehost__application_status_channel')
	writer := C.dlsym(library, c'winehost__report_application_status')
	if channel == unsafe { nil } || writer == unsafe { nil } {
		return error('generated bridge status functions are unavailable')
	}
	unsafe { check_channel(StatusChannel(channel), StatusWriter(writer))! }
	println('HOSTED STATUS PASS: private close-on-exec channel delivered real child outcomes and tolerated reader departure')
	health_channel := C.dlsym(library, c'winehost__health_channel')
	health_poll := C.dlsym(library, c'winehost__poll_health')
	if health_channel == unsafe { nil } || health_poll == unsafe { nil } {
		return error('generated bridge health functions are unavailable')
	}
	unsafe { check_health(StatusChannel(health_channel), HealthPoll(health_poll))! }
	println('HOSTED BRIDGE HEALTH PASS: nonblocking private channel, round trip before acknowledgement and malformed request refusal')
}

fn main() {
	check() or {
		eprintln(err)
		exit(1)
	}
}
