// SPDX-License-Identifier: GPL-2.0-or-later
module networkipv4

import authclient
import desktop.diagnosticlog
import os
import time

#include <errno.h>
#include <fcntl.h>
#include <poll.h>
#include <signal.h>
#include <sys/file.h>
#include <sys/socket.h>
#include <sys/stat.h>
#include <unistd.h>

fn C.accept4(int, voidptr, voidptr, int) int
fn C.bind(int, voidptr, u32) int
fn C.connect(int, voidptr, u32) int
fn C.dup2(int, int) int
fn C.flock(int, int) int
fn C.fork() int
fn C.fstat(int, &C.stat) int
fn C.listen(int, int) int
fn C.pipe(&i32) int
fn C.poll(voidptr, u64, int) int
fn C.recv(int, voidptr, uint, int) int
fn C.send(int, voidptr, uint, int) int
fn C.setsid() int
fn C.signal(int, voidptr) voidptr
fn C.unlink(&char) int
fn C.umask(u32) u32
fn C._exit(int)

const trial_directory = '/run/vinix-ipv4-trial'
const trial_socket = trial_directory + '/confirm.sock'

struct TrialAddress {
mut:
	family u16
	path   [108]u8
}

struct TrialPoll {
mut:
	fd      i32
	events  i16
	revents i16
}

struct Trial {
	before      GatewayState
	after       GatewayState
	fingerprint string
	seconds     int
}

fn trial_address() TrialAddress {
	mut address := TrialAddress{family: u16(C.AF_UNIX)}
	unsafe { vmemcpy(&address.path[0], trial_socket.str, trial_socket.len) }
	return address
}

fn open_trial_directory(create bool) !int {
	runtime := os.lstat('/run')!
	if runtime.get_filetype() != .directory || runtime.uid != 0 || runtime.mode & 0o022 != 0 {
		return error('the runtime directory is not controlled by root')
	}
	if create && !os.exists(trial_directory) {
		os.mkdir(trial_directory, mode: 0o700) or {
			if !os.exists(trial_directory) { return err }
		}
	}
	dir := C.open(&char(trial_directory.str), C.O_RDONLY | C.O_DIRECTORY | C.O_NOFOLLOW | C.O_CLOEXEC, 0)
	if dir < 0 { return error('no accessible IPv4 profile trial directory') }
	mut info := C.stat{}
	if C.fstat(dir, &info) != 0 || info.st_uid != 0 || info.st_mode & 0o777 != 0o700 {
		C.close(dir)
		return error('the IPv4 trial directory must be private to root')
	}
	return dir
}

fn open_trial_socket() !int {
	fd := C.socket(C.AF_UNIX, C.SOCK_SEQPACKET | C.SOCK_NONBLOCK | C.SOCK_CLOEXEC, 0)
	if fd < 0 { return error('cannot open the IPv4 trial confirmation socket') }
	return fd
}

fn listen_for_confirmation() !int {
	if previous := os.lstat(trial_socket) {
		if previous.get_filetype() != .socket || previous.uid != 0 {
			return error('unexpected file at the IPv4 trial confirmation socket')
		}
		os.rm(trial_socket)!
	}
	fd := open_trial_socket()!
	address := trial_address()
	mask := C.umask(0o177)
	bound := C.bind(fd, unsafe { &address }, u32(sizeof(TrialAddress)))
	C.umask(mask)
	if bound != 0 || C.listen(fd, 8) != 0 {
		C.close(fd)
		if bound == 0 { C.unlink(&char(trial_socket.str)) }
		return error('cannot listen for IPv4 trial confirmation')
	}
	return fd
}

fn wait_trial_input(fd int, wait_ms int) bool {
	mut ready := TrialPoll{fd: fd, events: C.POLLIN}
	return C.poll(&ready, 1, wait_ms) == 1 && ready.revents & C.POLLIN != 0
}

fn trial_stdio() bool {
	fd := C.open(c'/dev/null', C.O_RDWR | C.O_CLOEXEC, 0)
	if fd < 0 { return false }
	defer { if fd > 2 { C.close(fd) } }
	return C.dup2(fd, 0) == 0 && C.dup2(fd, 1) == 1 && C.dup2(fd, 2) == 2
}

fn (trial Trial) confirm_request(listener int, control int, deadline i64) bool {
	conn := C.accept4(listener, unsafe { nil }, unsafe { nil }, C.SOCK_NONBLOCK | C.SOCK_CLOEXEC)
	if conn < 0 { return false }
	defer { C.close(conn) }
	authclient.require_root_peer(conn) or { return false }
	// SOCK_SEQPACKET preserves the complete fingerprint as one message.
	// Bound per-connection time even for a client that never sends it.
	remaining := (deadline - time.sys_mono_now()) / time.millisecond
	if remaining <= 0 || !wait_trial_input(conn, if remaining < 250 { int(remaining) } else { 250 }) {
		return false
	}
	mut input := [65]u8{}
	count := C.recv(conn, &input[0], input.len, C.MSG_DONTWAIT)
	if count != 64 || unsafe { tos(&input[0], count) } != trial.fingerprint { return false }
	current := read_live_ipv4(control) or { return false }
	if current != trial.after || time.sys_mono_now() >= deadline { return false }
	byte := u8(1)
	return C.send(conn, unsafe { &byte }, 1, C.MSG_NOSIGNAL) == 1
}

fn (trial Trial) run(control int, listener int, startup int) int {
	C.signal(C.SIGPIPE, voidptr(1))
	if C.setsid() < 0 || !trial_stdio() { return 4 }
	change_profile(control, ProfileChange{
		expected: trial.before
		address: trial.after.address
		mask: trial.after.mask
		gateway: trial.after.gateway
	}) or { return 4 }
	start := time.sys_mono_now()
	deadline := start + i64(trial.seconds) * time.second
	ack := u8(1)
	// The old connection can disappear during apply. Keep the rollback
	// armed even if the caller never receives the startup acknowledgement.
	C.write(startup, unsafe { &ack }, 1)
	for time.sys_mono_now() < deadline {
		remaining := (deadline - time.sys_mono_now()) / time.millisecond
		if wait_trial_input(listener, if remaining > 0 { int(remaining) } else { 0 })
			&& trial.confirm_request(listener, control, deadline) {
			return 0
		}
	}
	// Use the expected post-apply state from the original successful CAS.
	// Reading a fresh revision here could undo a different administrator's move.
	change_profile(control, ProfileChange{
		expected: trial.after
		address: trial.before.address
		mask: trial.before.mask
		gateway: trial.before.gateway
	}) or { return if err.code() == C.EAGAIN { 2 } else { 3 } }
	return 1
}

fn start_profile_trial(control int, before GatewayState, fingerprint string, raw_profile string, duration string) ! {
	profile := parse_profile(raw_profile)!
	before.check_profile(profile)!
	check_profile_review(before, profile, fingerprint)!
	seconds := duration.int()
	if seconds < 5 || seconds > 120 || duration != seconds.str() {
		return error('use a whole IPv4 trial duration from 5 through 120 seconds')
	}
	dir := open_trial_directory(true)!
	defer { C.close(dir) }
	// Retain the directory lock in the detached worker for its full lifetime.
	if C.flock(dir, C.LOCK_EX | C.LOCK_NB) != 0 {
		return error('an IPv4 profile trial is already running')
	}
	listener := listen_for_confirmation()!
	defer { C.close(listener) }
	mut channel := [2]i32{}
	if C.pipe(&channel[0]) != 0 {
		C.unlink(&char(trial_socket.str))
		return error('cannot create the IPv4 trial startup channel')
	}
	after := GatewayState{
		...before
		revision: before.revision + 1
		address: profile.address
		mask: profile.mask()
		gateway: profile.gateway
	}
	worker := C.fork()
	if worker == 0 {
		C.close(channel[0])
		result := Trial{before, after, fingerprint, seconds}.run(control, listener, channel[1])
		C.close(channel[1])
		C.unlink(&char(trial_socket.str))
		if result != 4 {
			diagnosticlog.report_system(diagnosticlog.event(.service_exited, 'ipv4-trial',
				os.getpid(), result << 8))
		}
		C._exit(result)
	}
	C.close(channel[1])
	defer { C.close(channel[0]) }
	if worker < 0 {
		C.unlink(&char(trial_socket.str))
		return error('cannot start IPv4 trial supervisor')
	}
	mut ack := u8(0)
	if !wait_trial_input(channel[0], 5000) || C.read(channel[0], &ack, 1) != 1 || ack != 1 {
		return error('the IPv4 trial could not report startup. Check the live profile before retrying.')
	}
	println('eth0 trial applied for ${seconds} seconds. Confirm using fingerprint ${fingerprint}.')
}

fn confirm_profile_trial(fingerprint string) ! {
	if fingerprint.len != 64 || fingerprint.bytes().any(!(it >= `0` && it <= `9`)
		&& !(it >= `a` && it <= `f`)) {
		return error('use the exact 64-digit IPv4 profile review fingerprint')
	}
	dir := open_trial_directory(false)!
	defer { C.close(dir) }
	fd := open_trial_socket()!
	defer { C.close(fd) }
	address := trial_address()
	if C.connect(fd, unsafe { &address }, u32(sizeof(TrialAddress))) != 0 {
		return error('no active IPv4 profile trial')
	}
	authclient.require_root_peer(fd)!
	mut ack := u8(0)
	if C.send(fd, fingerprint.str, uint(fingerprint.len), C.MSG_NOSIGNAL) != fingerprint.len
		|| !wait_trial_input(fd, 1500) || C.recv(fd, &ack, 1, C.MSG_DONTWAIT) != 1 || ack != 1 {
		return error('the trial fingerprint is wrong, or the trial expired or was superseded')
	}
	println('eth0 trial confirmed for this boot.')
}
