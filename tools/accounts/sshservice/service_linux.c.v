// SPDX-License-Identifier: GPL-2.0-or-later
module sshservice

import authclient
import desktop.diagnosticlog
import json2
import os
import time

#include <fcntl.h>
#include <poll.h>
#include <signal.h>
#include <sys/file.h>
#include <sys/prctl.h>
#include <sys/socket.h>
#include <sys/un.h>
#include <sys/wait.h>
#include <unistd.h>

fn C.flock(int, int) int
fn C.fstat(int, &C.stat) int
fn C.fork() int
fn C.setsid() int
fn C.dup2(int, int) int
fn C.pipe(&i32) int
fn C._exit(int)
fn C.waitpid(int, &i32, int) int
fn C.execv(&char, &&char) int
fn C.setenv(&char, &char, int) int
fn C.kill(int, int) int
fn C.prctl(int, ...) int
fn C.getppid() int
fn C.signal(int, voidptr) voidptr
fn C.socket(int, int, int) int
fn C.bind(int, voidptr, u32) int
fn C.connect(int, voidptr, u32) int
fn C.accept(int, voidptr, voidptr) int
fn C.listen(int, int) int
fn C.send(int, voidptr, uint, int) int
fn C.recv(int, voidptr, uint, int) int
fn C.poll(voidptr, u64, int) int
fn C.umask(u32) u32

const daemon = '/usr/sbin/sshd'
const service_dir = '/run/vinix'
const socket_path = service_dir + '/ssh-service.sock'
const notify_path = service_dir + '/ssh-service-notify.sock'
const lock_path = service_dir + '/ssh-service.lock'
const startup_timeout_ms = 5000
const status_request = u8(1)
const stop_request = u8(2)
const reload_request = u8(3)
const invalid_configuration = u8(4)
const reload_unavailable = u8(5)
const configuration_error = 'OpenSSH configuration or host keys failed validation'
struct ListenerStatus {
	version              int = 1
	running              bool
	boot_profile_present bool
}

struct SocketAddress {
mut:
	family u16
	path   [108]u8
}

struct PollFd {
mut:
	fd      i32
	events  i16
	revents i16
}

fn address(path string) SocketAddress {
	mut result := SocketAddress{ family: u16(C.AF_UNIX) }
	unsafe { vmemcpy(&result.path[0], path.str, path.len) }
	return result
}

fn check_directory(path string) ! {
	info := os.lstat(path)!
	if info.get_filetype() != .directory || info.uid != 0 || info.mode & 0o022 != 0 {
		return error('the SSH service runtime directory is not controlled by root')
	}
}

fn lock() !int {
	fd := C.open(&char(lock_path.str), C.O_CREAT | C.O_RDWR | C.O_CLOEXEC | C.O_NOFOLLOW, 0o600)
	if fd < 0 { return error('cannot open the SSH service lock') }
	mut info := C.stat{}
	if C.fstat(fd, &info) != 0 || info.st_uid != 0 || info.st_nlink != 1
		|| info.st_mode & 0o170777 != 0o100600 || C.flock(fd, C.LOCK_EX | C.LOCK_NB) != 0 {
		C.close(fd)
		return error('the SSH service is already starting or running, or its lock is unsafe')
	}
	return fd
}

fn bind_socket(path string, kind int) !int {
	if info := os.lstat(path) {
		if info.get_filetype() != .socket || info.uid != 0 {
			return error('unexpected file at the SSH service socket')
		}
		os.rm(path)!
	}
	fd := C.socket(C.AF_UNIX, kind | C.SOCK_CLOEXEC | C.SOCK_NONBLOCK, 0)
	if fd < 0 { return error('cannot create the SSH service socket') }
	local := address(path)
	mask := C.umask(0o177)
	bound := C.bind(fd, unsafe { &local }, u32(sizeof(SocketAddress)))
	C.umask(mask)
	if bound != 0 {
		C.close(fd)
		return error('cannot bind the SSH service socket')
	}
	return fd
}

fn listen() !int {
	fd := bind_socket(socket_path, C.SOCK_STREAM)!
	if C.listen(fd, 8) != 0 {
		C.close(fd)
		os.rm(socket_path) or {}
		return error('cannot listen on the SSH service socket')
	}
	return fd
}

fn readable(fd int, timeout int) bool {
	mut entry := PollFd{ fd: fd, events: C.POLLIN }
	return C.poll(&entry, 1, timeout) == 1 && entry.revents & C.POLLIN != 0
}

fn send_byte(fd int, byte u8) bool {
	return C.send(fd, unsafe { &byte }, 1, C.MSG_NOSIGNAL) == 1
}

fn receive_byte(fd int, timeout int) u8 {
	mut byte := u8(0)
	if readable(fd, timeout) && C.recv(fd, &byte, 1, C.MSG_DONTWAIT) == 1 { return byte }
	return 0
}

fn request(operation u8) !bool {
	fd := C.socket(C.AF_UNIX, C.SOCK_STREAM | C.SOCK_CLOEXEC | C.SOCK_NONBLOCK, 0)
	if fd < 0 { return error('cannot connect to the SSH service') }
	defer { C.close(fd) }
	local := address(socket_path)
	if C.connect(fd, unsafe { &local }, u32(sizeof(SocketAddress))) != 0 {
		if C.errno in [C.ENOENT, C.ECONNREFUSED] { return false }
		return error('SSH service control is unavailable')
	}
	authclient.require_root_peer(fd)!
	if send_byte(fd, operation) {
		reply := receive_byte(fd, 7000)
		if reply == operation { return true }
		if operation == reload_request {
			if reply == invalid_configuration { return error(configuration_error) }
			if reply == reload_unavailable { return error('cannot signal the managed OpenSSH listener') }
		}
	}
	return error('SSH service did not confirm the request')
}

fn verify_configuration(quiet bool) ! {
	pid := launch_sshd(c'-t', quiet, '')
	if pid <= 0 { return error(configuration_error) }
	// Keep validation within the control client's deadline, including a blocked
	// read of a root-configured Include or HostKey file.
	deadline := time.sys_mono_now() + 5 * time.second
	for {
		waited, status := wait_daemon(pid, C.WNOHANG)
		if waited == pid && status == 0 { return }
		if waited != 0 { return error(configuration_error) }
		if time.sys_mono_now() >= deadline { break }
		time.sleep(100 * time.millisecond)
	}
	C.kill(pid, C.SIGKILL)
	wait_daemon(pid, 0)
	return error(if quiet { 'OpenSSH configuration validation timed out' } else { configuration_error })
}

fn null_stdio() bool {
	fd := C.open(c'/dev/null', C.O_RDWR, 0)
	if fd < 0 { return false }
	defer { if fd > 2 { C.close(fd) } }
	return C.dup2(fd, 0) == 0 && C.dup2(fd, 1) == 1 && C.dup2(fd, 2) == 2
}

fn launch_sshd(option &char, quiet bool, notification string) int {
	parent := os.getpid()
	mut argv := [&char(daemon.str), option, c'-o', c'PidFile=none', &char(unsafe { nil })]!
	pid := C.fork()
	if pid == 0 {
		C.signal(C.SIGPIPE, unsafe { nil })
		if C.prctl(C.PR_SET_PDEATHSIG, u64(C.SIGTERM), u64(0), u64(0), u64(0)) != 0
			|| C.getppid() != parent {
			C._exit(126)
		}
		// A standalone check reports fixed diagnostics through the auth action.
		if quiet && !null_stdio() { C._exit(126) }
		if notification != '' && C.setenv(c'NOTIFY_SOCKET', &char(notification.str), 1) != 0 {
			C._exit(126)
		}
		C.execv(argv[0], &argv[0])
		C._exit(127)
	}
	return pid
}

fn wait_daemon(pid int, options int) (int, i32) {
	mut status := i32(0)
	for {
		waited := C.waitpid(pid, &status, options)
		if waited >= 0 || C.errno != C.EINTR { return waited, status }
	}
	return -1, 0
}

fn report_lifecycle(kind diagnosticlog.Kind, pid int, value int) {
	journal := diagnosticlog.system() or { return }
	journal.report(diagnosticlog.event(kind, 'sshd', pid, value))
}

// Only the supervisor waits for this child. Report the status when waitpid
// consumes it, including a child that exits during a status or stop request.
fn observe_daemon(pid int, options int) bool {
	waited, status := wait_daemon(pid, options)
	if waited == pid { report_lifecycle(.service_exited, pid, status) }
	return waited == 0
}

fn stop_daemon(pid int) {
	if !observe_daemon(pid, C.WNOHANG) { return }
	C.kill(pid, C.SIGTERM)
	for _ in 0 .. 40 {
		if !observe_daemon(pid, C.WNOHANG) { return }
		time.sleep(100 * time.millisecond)
	}
	if !observe_daemon(pid, C.WNOHANG) { return }
	if C.kill(pid, C.SIGKILL) == 0 { report_lifecycle(.service_stop_timeout, pid, 0) }
	_ = observe_daemon(pid, 0)
}

fn reload_daemon(pid int) u8 {
	verify_configuration(false) or {
		unsafe { err.free() }
		report_lifecycle(.service_reload_failed, pid, 1)
		return invalid_configuration
	}
	if observe_daemon(pid, C.WNOHANG) && C.kill(pid, C.SIGHUP) == 0 {
		report_lifecycle(.service_reload_requested, pid, 0)
		return reload_request
	}
	report_lifecycle(.service_reload_failed, pid, 2)
	return reload_unavailable
}

fn serve(listener int, ready int) {
	notifier := notification_socket() or { return }
	defer {
		C.close(notifier)
		os.rm(notify_path) or {}
	}
	// Run a foreground listener. Keep ownership of its process identity until
	// waitpid reaps it, so signals never select a process from a stale PID file.
	pid := launch_sshd(c'-D', false, notify_path)
	if pid <= 0 { return }
	result, status := wait_for_ready(notifier, pid)
	mut startup := [if result == 0 { u8(1) } else if result == pid { u8(2) } else { u8(0) }, u8(status >> 8)]!
	acknowledged := C.write(ready, &startup[0], startup.len) == startup.len
	if result != 0 { return }
	if !acknowledged {
		stop_daemon(pid)
		return
	}
	C.close(ready)
	report_lifecycle(.service_started, pid, 0)
	for observe_daemon(pid, C.WNOHANG) {
		if !control_ready(listener, notifier) { continue }
		connection := C.accept(listener, unsafe { nil }, unsafe { nil })
		if connection < 0 { continue }
		if C.fcntl(connection, C.F_SETFD, C.FD_CLOEXEC) != 0 {
			C.close(connection)
			continue
		}
		operation := if _ := authclient.require_root_peer(connection) {
			receive_byte(connection, 300)
		} else {
			unsafe { err.free() }
			u8(0)
		}
		if operation == stop_request {
			stop_daemon(pid)
			os.rm(socket_path) or {}
			_ = send_byte(connection, operation)
			C.close(connection)
			break
		}
		if operation == status_request && observe_daemon(pid, C.WNOHANG) {
			_ = send_byte(connection, operation)
		}
		if operation == reload_request {
			_ = send_byte(connection, reload_daemon(pid))
		}
		C.close(connection)
	}
}

fn start(boot bool) ! {
	if request(status_request)! { return }
	fd := lock()!
	defer { C.close(fd) }
	if boot && !restore_autostart()! { return }
	verify_configuration(false)!
	listener := listen()!
	defer { C.close(listener) }
	mut channel := [2]i32{}
	if C.pipe(&channel[0]) != 0 {
		os.rm(socket_path) or {}
		return error('cannot create the SSH service startup channel')
	}
	if C.fcntl(channel[1], C.F_SETFD, C.FD_CLOEXEC) != 0 {
		C.close(channel[0])
		C.close(channel[1])
		os.rm(socket_path) or {}
		return error('cannot protect the SSH service startup channel')
	}
	worker := C.fork()
	if worker == 0 {
		C.close(channel[0])
		C.signal(C.SIGPIPE, voidptr(1))
		if C.setsid() >= 0 && null_stdio() { serve(listener, channel[1]) }
		os.rm(socket_path) or {}
		C._exit(0)
	}
	C.close(channel[1])
	defer { C.close(channel[0]) }
	if worker < 0 {
		os.rm(socket_path) or {}
		return error('cannot start the SSH service supervisor')
	}
	mut startup := [2]u8{}
	if !readable(channel[0], startup_timeout_ms + 1000) || C.read(channel[0], &startup[0], startup.len) != startup.len {
		// Closing the read end makes a delayed startup fail its acknowledgement.
		return error('the SSH service failed to report startup')
	}
	if startup[0] != 1 {
		// The worker cleans up both socket paths before the next start may run.
		wait_daemon(worker, 0)
		if startup[0] == 2 { return error('OpenSSH exited during startup (status ${startup[1]})') }
		return error('OpenSSH did not report listener readiness')
	}
}

pub fn run(args []string) ! {
	if args.len != 1 || args[0] !in ['status', 'status-json', 'check', 'start', 'stop', 'reload', 'enable', 'disable', 'boot'] {
		return error('usage: vinix-system ssh status|status-json|check|start|stop|reload|enable|disable|boot')
	}
	if args[0] == 'check' {
		verify_configuration(true) or {
			report_lifecycle(.service_check_failed, 0, 0)
			return err
		}
		report_lifecycle(.service_check_passed, 0, 0)
		println('OpenSSH configuration and host keys passed validation')
		return
	}
	check_directory('/run')!
	if !os.exists(service_dir) && args[0] in ['start', 'boot'] {
		os.mkdir(service_dir, mode: 0o755) or { if !os.exists(service_dir) { return err } }
	}
	if os.exists(service_dir) { check_directory(service_dir)! }
	match args[0] {
		'enable' {
			save_autostart()!
			println('Saved OpenSSH configuration, host keys, and boot startup')
		}
		'disable' {
			disable_autostart()!
			println('Removed saved OpenSSH configuration and boot startup')
		}
		'start', 'boot' {
			if args[0] == 'boot' && !os.exists('/root/' + profile_name) && !os.is_link('/root/' + profile_name) { return }
			start(args[0] == 'boot') or {
				report_lifecycle(.service_start_failed, 0, 0)
				return err
			}
			if args[0] == 'start' { println('Managed OpenSSH listener running') }
		}
		'stop' {
			request(stop_request)!
			println('Managed OpenSSH listener stopped')
		}
		'reload' {
			if !request(reload_request)! { return error('the managed OpenSSH listener is stopped') }
			println('Managed OpenSSH listener reload requested')
		}
		'status-json' {
			status := ListenerStatus{
				running: request(status_request)!
				boot_profile_present: boot_profile_present()!
			}
			line := json2.encode(status)
			defer { unsafe { line.free() } }
			println(line)
		}
		else {
			if request(status_request)! {
				println('Managed OpenSSH listener running')
			} else {
				println('Managed OpenSSH listener stopped')
			}
		}
	}
}
