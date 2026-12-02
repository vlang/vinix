// Copyright (c) 2026 Alexander Medvednikov. All rights reserved.
// Use of this source code is governed by a GPL v2 license
// that can be found in the LICENSE file.

// SPDX-License-Identifier: GPL-2.0-or-later
// V implementation of the desktop's POSIX boundary. Only declarations and
// constants come from libc headers; there are no custom C function bodies.
// Import vlib's declarations rather than inventing incompatible duplicates.
module main

#flag -I @VMODROOT

import os as platform_os
import time as platform_time
import term.termios
import desktop.ptycore
import tools.packages.x11auth
import loginchannel

#include <dirent.h>

#include <errno.h>

#include <fcntl.h>

#include <poll.h>

#include <pwd.h>

#include <sys/ioctl.h>

#include <sys/mman.h>

#include <sys/reboot.h>

#include <sys/socket.h>

#include <sys/stat.h>

#include <sys/wait.h>

#include <signal.h>

#include <stdlib.h>

#include <termios.h>

#include <time.h>

#include <unistd.h>

#include "libc_compat.h"

fn C.fstat(fd int, buf &C.stat) int

fn C.lstat(path &char, buf &C.stat) int

// Declared where it is called: the client tests build this file without the
// applications that also declare it.
fn C.fstatat(dirfd int, path &char, buf &C.stat, flags int) int

fn C.posix_openpt(flags int) int

fn C.grantpt(fd int) int

fn C.unlockpt(fd int) int

fn C.ptsname(fd int) &char

fn C.setsid() int

fn C.mmap(base voidptr, length uint, prot int, flags int, fd int, offset i64) voidptr

fn C.munmap(base voidptr, length uint) int

fn C.lseek(fd int, offset i64, whence int) i64

fn C.unlink(path &char) int

struct C.passwd {
	pw_name  &char
	pw_dir   &char
	pw_shell &char
}

fn C.getpwuid(uid u32) &C.passwd

// loginchannel declares this struct too, and V keeps whichever declaration
// it reads first, so both leave the fields public.
struct C.pollfd {
pub mut:
	fd      int
	events  i16
	revents i16
}

fn C.poll(fds &C.pollfd, count uint, timeout int) int

fn C.socketpair(domain i32, kind i32, protocol i32, fds &i32) i32

fn C.send(sockfd i32, buf voidptr, len uint, flags i32) i32

// Match vlib/net's declaration if a native application also imports it.
fn C.fcntl(fd int, cmd int, arg ...voidptr) int

// reboot(2) takes an int; the three commands it accepts are spelled as
// unsigned values because two of them do not fit a positive int.
fn C.reboot(command u32) int

fn C.sync()

fn desktop_open_rw(path string) int {
	// Keep `os` imported for its canonical POSIX C declarations.
	_ = platform_os.path_separator
	return C.open(&char(path.str), C.O_RDWR)
}

// Match init's GPU desktop selection: an accessible render node means the
// kernel has registered a GPU driver for this boot.
fn desktop_gpu_driver_enabled() bool {
	fd := desktop_open_rw('/dev/dri/renderD128')
	if fd < 0 {
		return false
	}
	desktop_close(fd)
	return true
}

fn desktop_create_truncated(path string) int {
	return C.open(&char(path.str), C.O_WRONLY | C.O_CREAT | C.O_TRUNC, 0o644)
}

fn desktop_open_ro_nonblock(path string) int {
	return C.open(&char(path.str), C.O_RDONLY | C.O_NONBLOCK)
}

fn desktop_close(fd int) int {
	return C.close(fd)
}

fn desktop_seek_start(fd int, offset u64) bool {
	if offset > u64(0x7fffffffffffffff) {
		return false
	}
	return C.lseek(fd, i64(offset), C.SEEK_SET) == i64(offset)
}

fn desktop_read(fd int, buffer voidptr, count u64) i64 {
	// vlib's POSIX read declaration returns int. Our bounded device packets
	// are tiny; refuse a count that could make that result truncate.
	if count > 0x7fffffff {
		return -1
	}
	return i64(C.read(fd, buffer, uint(count)))
}

fn desktop_ioctl(fd int, request u64, argument voidptr) int {
	return termios.ioctl(fd, request, argument)
}

fn desktop_mmap_shared(fd int, length u64) voidptr {
	mapping := C.mmap(unsafe { nil }, uint(length), C.PROT_READ | C.PROT_WRITE, C.MAP_SHARED, fd, 0)
	if mapping == voidptr(C.MAP_FAILED) {
		return unsafe { nil }
	}
	return mapping
}

fn desktop_mmap_readonly(fd int, length u64) voidptr {
	mapping := C.mmap(unsafe { nil }, uint(length), C.PROT_READ, C.MAP_SHARED, fd, 0)
	if mapping == voidptr(C.MAP_FAILED) {
		return unsafe { nil }
	}
	return mapping
}

fn desktop_munmap(base voidptr, length u64) int {
	return C.munmap(base, uint(length))
}

fn desktop_unlink(path string) int {
	return C.unlink(&char(path.str))
}

struct TerminalState {
mut:
	attributes         termios.Termios
	flags              int = -1
	restore_attributes bool
	restore_flags      bool
}

fn terminal_input_raw(saved termios.Termios) termios.Termios {
	mut raw := saved
	// Cast each flag before combining them. C.ECHO carries the C header's own
	// type, which is not int on every platform, and an uncast three-way `or`
	// leaves the checker with no type for the result at all — which is what
	// stopped these files building on a macOS host, and with them every test
	// that stages them.
	lflags := termios.flag(int(C.ICANON) | int(C.ECHO) | int(C.ISIG))
	raw.c_lflag &= termios.invert(lflags)
	raw.c_cc[C.VMIN] = 0
	raw.c_cc[C.VTIME] = 0
	return raw
}

fn desktop_terminal_raw(fd int) TerminalState {
	mut saved := TerminalState{}
	if termios.tcgetattr(fd, mut saved.attributes) == 0 {
		mut raw := terminal_input_raw(saved.attributes)
		saved.restore_attributes = termios.tcsetattr(fd, C.TCSANOW, mut raw) == 0
	}
	saved.flags = C.fcntl(fd, C.F_GETFL)
	if saved.flags >= 0 {
		// Preserve all existing descriptor flags, and restore them on exit.
		saved.restore_flags = C.fcntl(fd, C.F_SETFL, saved.flags | C.O_NONBLOCK) == 0
	}
	return saved
}

fn desktop_terminal_restore(fd int, mut saved TerminalState) {
	if saved.restore_attributes {
		termios.tcsetattr(fd, C.TCSANOW, mut saved.attributes)
		saved.restore_attributes = false
	}
	if saved.restore_flags {
		C.fcntl(fd, C.F_SETFL, saved.flags)
		saved.restore_flags = false
	}
}

fn desktop_realtime() (i64, i64) {
	mut stamp := C.timespec{}
	if C.clock_gettime(C.CLOCK_REALTIME, &stamp) != 0 {
		return -1, 0
	}
	return stamp.tv_sec, stamp.tv_nsec
}

fn desktop_build_epoch() i64 {
	// The boot archive's unpacker does not preserve file modification times.
	// ARM64 packages carry their own timestamp, including when reused from cache.
	epoch := i64($d('vinix_build_epoch', 0))
	if epoch > 0 {
		return epoch
	}
	executable := platform_os.executable()
	defer {
		unsafe { executable.free() }
	}
	mut info := C.stat{}
	if executable.len == 0 || unsafe { C.stat(&char(executable.str), &info) } != 0 {
		return 0
	}
	return i64(info.st_mtime)
}

// UINT64_MAX is an explicit failed-clock sentinel, shared by both clients.
fn desktop_monotonic_ms() u64 {
	mut stamp := C.timespec{}
	if C.clock_gettime(C.CLOCK_MONOTONIC, &stamp) != 0 || stamp.tv_sec < 0
		|| stamp.tv_nsec < 0 || stamp.tv_nsec >= 1_000_000_000
		|| u64(stamp.tv_sec) > (~u64(0) - 999) / 1000 {
		return ~u64(0)
	}
	return u64(stamp.tv_sec) * 1000 + u64(stamp.tv_nsec) / 1_000_000
}

// desktop_monotonic_us is the monotonic clock in microseconds, for --stats: a
// partial frame takes less than a millisecond to compose.
fn desktop_monotonic_us() i64 {
	mut stamp := C.timespec{}
	if C.clock_gettime(C.CLOCK_MONOTONIC, &stamp) != 0 || stamp.tv_sec < 0 {
		return 0
	}
	return i64(stamp.tv_sec) * 1_000_000 + i64(stamp.tv_nsec) / 1000
}

// A positive frame interval must always produce a real sleep, even when the
// render already consumed the budget. On Vinix/ARM64 the blocking scheduler
// path also pumps polled console devices, including the shared Apple
// keyboard/touchpad transport. Returning zero for an over-budget drag can
// therefore starve the input needed to end that same drag.
fn desktop_frame_wait_ms(elapsed i64, interval i64) i64 {
	if interval <= 0 {
		return 0
	}
	remaining := interval - elapsed
	return if remaining > 0 { remaining } else { 1 }
}

fn desktop_sleep_ms(milliseconds i64) {
	// Keep `time` imported for its canonical POSIX C declarations.
	_ = platform_time.nanosecond
	if milliseconds <= 0 {
		return
	}
	mut request := C.timespec{ tv_sec: milliseconds / 1000, tv_nsec: (milliseconds % 1000) * 1_000_000 }
	mut remainder := C.timespec{}
	for _ in 0 .. 4 {
		if C.nanosleep(&request, &remainder) == 0 || C.errno != C.EINTR {
			return
		}
		request = remainder
	}
}

// Wait until either input source has something new, or until the compositor's
// next housekeeping deadline. Both descriptors remain nonblocking: readiness
// only parks this thread efficiently instead of changing read semantics.
fn desktop_wait_for_input(pointer_fd int, keyboard_fd int, milliseconds i64) {
	if milliseconds <= 0 {
		return
	}
	mut fds := [2]C.pollfd{}
	mut count := 0
	if pointer_fd >= 0 {
		fds[count] = C.pollfd{
			fd: pointer_fd
			events: i16(C.POLLIN)
		}
		count++
	}
	if keyboard_fd >= 0 {
		fds[count] = C.pollfd{
			fd: keyboard_fd
			events: i16(C.POLLIN)
		}
		count++
	}
	if count == 0 {
		desktop_sleep_ms(milliseconds)
		return
	}
	timeout := if milliseconds > 0x7fffffff { 0x7fffffff } else { int(milliseconds) }
	C.poll(&fds[0], uint(count), timeout)
}

// Read a whole file into a caller-supplied buffer, returning the byte count or
// -1. The desktop only ever does this for a wallpaper, whose size it has
// already asked for with desktop_stat().
fn desktop_read_file(path string, buffer voidptr, max u64) i64 {
	fd := C.open(&char(path.str), C.O_RDONLY)
	if fd < 0 {
		return -1
	}
	mut total := u64(0)
	for total < max {
		got := desktop_read(fd, unsafe { voidptr(&u8(buffer) + total) }, max - total)
		if got < 0 {
			C.close(fd)
			return -1
		}
		if got == 0 {
			break
		}
		total += u64(got)
	}
	C.close(fd)
	return i64(total)
}

// Replace a regular file with a caller-supplied buffer. The text editor is
// deliberately built on this small POSIX boundary instead of importing os:
// the desktop already has to control exactly which libc surface is available
// in the static Vinix build, and a whole-file save is all the editor needs.
fn desktop_write_file(path string, buffer voidptr, count u64) bool {
	fd := C.open(&char(path.str), C.O_WRONLY | C.O_CREAT | C.O_TRUNC, 0o644)
	if fd < 0 {
		return false
	}
	mut total := u64(0)
	for total < count {
		wrote := desktop_write(fd, unsafe { voidptr(&u8(buffer) + total) }, count - total)
		if wrote < 0 {
			if C.errno == C.EINTR {
				continue
			}
			C.close(fd)
			return false
		}
		if wrote == 0 {
			C.close(fd)
			return false
		}
		total += u64(wrote)
	}
	return C.close(fd) == 0
}

// A child process and its pseudo-terminal master.
struct SpawnedShell {
	pid      int
	terminal int
}

// Linux/Vinix's struct winsize is four unsigned shorts. Keep the ABI shape in
// V because the Vinix C backend does not import tagged C struct declarations.
struct DesktopWinSize {
mut:
	rows    u16
	columns u16
	width   u16
	height  u16
}

// Both architecture images follow Alpine's standard command layout.
const desktop_command_path = '/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin'

struct DesktopSessionIdentity {
	uid   u32
	name  string
	home  string
	shell string
}

// The effective account, rather than inherited HOME/USER values, owns the
// desktop's files and child processes. Legacy images without passwd can still
// start their root compositor; a missing ordinary account must fail closed.
fn desktop_missing_identity(uid u32) !DesktopSessionIdentity {
	if uid != 0 {
		return error('no account for effective uid ${uid}')
	}
	return DesktopSessionIdentity{uid: 0, name: 'root', home: '/root', shell: '/bin/zsh'}
}

fn desktop_identity_path_valid(path string) bool {
	if !path.starts_with('/') {
		return false
	}
	for byte in path {
		if byte < 0x20 || byte == 0x7f {
			return false
		}
	}
	return true
}

fn desktop_account_identity(uid u32, name string, home string, shell string) !DesktopSessionIdentity {
	if name.len == 0 || name.contains('=') || name.contains(':') || name.contains('/') {
		return error('invalid account name for effective uid ${uid}')
	}
	for byte in name {
		if byte <= 0x20 || byte == 0x7f {
			return error('invalid account name for effective uid ${uid}')
		}
	}
	if !desktop_identity_path_valid(home) || (shell.len > 0 && !desktop_identity_path_valid(shell)) {
		return error('invalid home or shell for effective uid ${uid}')
	}
	return DesktopSessionIdentity{
		uid: uid
		name: name.clone()
		home: home.clone()
		shell: if shell.len > 0 { shell.clone() } else { '/bin/sh' }
	}
}

fn desktop_session_identity() DesktopSessionIdentity {
	$if vinix_gallery ? {
		// desktop/tools/gallery renders the apps on a development host. Give
		// them a fixture account, so what they save stays in its scratch home
		// instead of the host user's.
		return DesktopSessionIdentity{
			uid:   u32(C.geteuid())
			name:  'vinix'
			home:  platform_os.getenv('VINIX_GALLERY_HOME')
			shell: '/bin/sh'
		}
	}
	uid := u32(C.geteuid())
	account := C.getpwuid(uid)
	if account == unsafe { nil } {
		return desktop_missing_identity(uid) or {
			eprintln('vinix-desktop: ${err}')
			exit(1)
		}
	}
	if account.pw_name == unsafe { nil } || account.pw_dir == unsafe { nil } {
		eprintln('vinix-desktop: incomplete account for effective uid ${uid}')
		exit(1)
	}
	// getpwuid owns these static strings; desktop_account_identity copies them
	// before another lookup can replace them.
	name := unsafe { tos2(&u8(account.pw_name)) }
	home := unsafe { tos2(&u8(account.pw_dir)) }
	shell := if account.pw_shell == unsafe { nil } { '' } else { unsafe { tos2(&u8(account.pw_shell)) } }
	return desktop_account_identity(uid, name, home, shell) or {
		eprintln('vinix-desktop: ${err}')
		exit(1)
	}
}

const desktop_identity = desktop_session_identity()
const desktop_home = desktop_identity.home

// Ordinary seats can write only inside the runtime directory prepared by the
// account service. Keep the root marker used by the PID 1 reload watchdog.
fn desktop_ready_path(uid u32) string {
	if uid == 0 {
		return '/run/vinix-desktop-ready'
	}
	text := uid.str()
	defer { unsafe { text.free() } }
	return '/run/user/' + text + '/vinix-desktop-ready'
}

const desktop_session_ready_path = desktop_ready_path(desktop_identity.uid)
const desktop_user_entry = 'USER=${desktop_identity.name}'
const desktop_logname_entry = 'LOGNAME=${desktop_identity.name}'
const desktop_shell_entry = 'SHELL=${desktop_identity.shell}'
const desktop_runtime_entry = 'XDG_RUNTIME_DIR=/run/user/${desktop_identity.uid}'
const desktop_config_entry = 'XDG_CONFIG_HOME=${desktop_home}/.config'
const desktop_cache_entry = 'XDG_CACHE_HOME=${desktop_home}/.cache'
const desktop_data_entry = 'XDG_DATA_HOME=${desktop_home}/.local/share'
const desktop_state_entry = 'XDG_STATE_HOME=${desktop_home}/.local/state'

enum ExternalProgramResult {
	success
	unavailable
	spawn_failed
	wait_failed
	failed
}

// Run a framebuffer application as a child of the desktop and wait until it
// gives the display back. The caller closes the desktop's device descriptors
// first; inheriting the console is intentional, as Xorg uses it for its VT.
fn desktop_run_external(path string) ExternalProgramResult {
	if path == '' || C.access(&char(path.str), C.X_OK) != 0 {
		return .unavailable
	}

	argv := [&char(path.str), &char(unsafe { nil })]
	path_entry := 'PATH=${desktop_command_path}'
	home_entry := 'HOME=${desktop_home}'
	envp := [&char(path_entry.str), &char(home_entry.str), c'TERM=linux', &char(desktop_user_entry.str), &char(desktop_logname_entry.str),
		&char(desktop_shell_entry.str), &char(desktop_runtime_entry.str), &char(desktop_config_entry.str), &char(desktop_cache_entry.str), &char(desktop_data_entry.str), &char(desktop_state_entry.str), c'LD_LIBRARY_PATH=/usr/lib:/usr/lib/xorg/modules',
		c'LIBGL_DRIVERS_PATH=/usr/lib/xorg/modules/dri:/usr/lib/dri',
		c'SSL_CA_CERT_FILE=/etc/ssl/certs/ca-certificates.crt', &char(unsafe { nil })]

	pid := C.fork()
	if pid < 0 {
		return .spawn_failed
	}
	if pid == 0 {
		C.execve(&char(path.str), argv.data, envp.data)
		C._exit(127)
	}

	mut status := i32(0)
	for {
		waited := C.waitpid(pid, &status, 0)
		if waited == pid {
			return if status == 0 { .success } else { .failed }
		}
		if waited < 0 && C.errno == C.EINTR {
			continue
		}
		return .wait_failed
	}
	return .wait_failed
}

// Start a shell for the terminal.
//
// The master is retained by the desktop. The child starts a new session,
// claims the slave as its controlling terminal and attaches it to all three
// standard streams. This is what gives the shell normal echo, signals and job
// control instead of requiring a private prompt protocol over pipes.
//
// The master comes back non-blocking, so polling it once per compositor frame
// never stalls. A non-empty `command` runs through /bin/sh on the same PTY
// instead; it is expected to exec the interactive shell when it is done.
fn desktop_spawn_shell(path string, command string, rows int, columns int, width int, height int) ?SpawnedShell {
	master := C.posix_openpt(C.O_RDWR | C.O_NOCTTY | C.O_CLOEXEC)
	if master < 0 {
		return none
	}
	if C.grantpt(master) != 0 || C.unlockpt(master) != 0 {
		C.close(master)
		return none
	}
	slave_name := C.ptsname(master)
	if slave_name == unsafe { nil } {
		C.close(master)
		return none
	}
	slave := C.open(slave_name, C.O_RDWR | C.O_NOCTTY | C.O_CLOEXEC)
	if slave < 0 {
		C.close(master)
		return none
	}
	// Set geometry before the shell starts. Starting at 0x0 and resizing after
	// the first prompt makes a real shell handle SIGWINCH by drawing that prompt
	// twice, which is precisely the synthetic-looking behavior PTYs remove.
	if !desktop_terminal_winsize(slave, rows, columns, width, height) {
		C.close(slave)
		C.close(master)
		return none
	}

	// Built before the fork. Between fork and execve the child may call only
	// async-signal-safe functions, which allocating is not.
	program := if command.len > 0 { '/bin/sh' } else { path }
	argv := if command.len > 0 {
		[c'/bin/sh', c'-c', &char(command.str), &char(unsafe { nil })]
	} else {
		[&char(path.str), c'-i', &char(unsafe { nil })]
	}
	path_entry := 'PATH=${desktop_command_path}'
	home_entry := 'HOME=${desktop_home}'
	// A valid terminal type is required by terminal applications such as tmux.
	// `linux` is available in ncurses-terminfo-base, including when tmux is
	// installed through pkg, and the terminal parser accepts its ANSI output.
	mut envp := [&char(path_entry.str), &char(home_entry.str), c'TERM=linux', c'LANG=C.UTF-8', &char(desktop_user_entry.str),
		&char(desktop_logname_entry.str), &char(desktop_shell_entry.str), &char(desktop_runtime_entry.str), &char(desktop_config_entry.str), &char(desktop_cache_entry.str), &char(desktop_data_entry.str), &char(desktop_state_entry.str), c'LD_LIBRARY_PATH=/usr/lib:/usr/lib/xorg/modules',
		c'LIBGL_DRIVERS_PATH=/usr/lib/xorg/modules/dri:/usr/lib/dri',
		c'SSL_CA_CERT_FILE=/etc/ssl/certs/ca-certificates.crt']
	// Commands in the shell can drive this window's taskbar button directly.
	taskbar_status_writer.resolve()
	status_entry := '${taskbar_status_env}=${taskbar_status_writer.path}'
	if taskbar_status_writer.path.len > 0 {
		envp << &char(status_entry.str)
	}
	envp << &char(unsafe { nil })

	pid := C.fork()
	if pid < 0 {
		C.close(slave)
		C.close(master)
		return none
	}
	if pid == 0 {
		C.close(master)
		if C.setsid() < 0 || desktop_ioctl(slave, u64(C.TIOCSCTTY), unsafe { nil }) != 0 {
			C._exit(126)
		}
		C.dup2(slave, 0)
		C.dup2(slave, 1)
		C.dup2(slave, 2)
		if slave > 2 {
			C.close(slave)
		}
		// Start in the home directory rather than wherever the compositor was
		// started from, which is `/` -- a read-only system directory that an
		// interactive shell has no business writing into. An interactive zsh is
		// not a login shell, so nothing else moves it there. A failure is not
		// fatal: a shell in the wrong directory still beats no shell.
		C.chdir(&char(desktop_home.str))
		C.execve(&char(program.str), argv.data, envp.data)
		C._exit(127)
	}

	C.close(slave)
	flags := C.fcntl(master, C.F_GETFL)
	if flags < 0 || C.fcntl(master, C.F_SETFL, flags | C.O_NONBLOCK) != 0 {
		C.close(master)
		_ = desktop_terminate_child(pid)
		return none
	}
	return SpawnedShell{
		pid: pid
		terminal: master
	}
}

// A package terminal starts the trusted service directly, never a root shell.
fn desktop_spawn_terminal_command(argv []string, rows int, columns int, width int, height int) ?SpawnedShell {
	path := 'PATH=' + desktop_command_path
	home := 'HOME=' + desktop_home
	mut environment := [path, home, 'TERM=linux', 'LANG=C.UTF-8', desktop_user_entry, desktop_logname_entry,
		desktop_shell_entry, desktop_runtime_entry, desktop_config_entry, desktop_cache_entry,
		desktop_data_entry, desktop_state_entry]
	defer { unsafe { path.free(); home.free(); (&array(&environment)).free() } }
	child := ptycore.spawn(argv, environment, desktop_home, rows, columns, width, height) or { return none }
	return SpawnedShell{ pid: child.pid, terminal: child.terminal }
}

fn desktop_terminal_winsize(fd int, rows int, columns int, width int, height int) bool {
	if fd < 0 || rows <= 0 || columns <= 0 {
		return false
	}
	mut size := DesktopWinSize{
		rows: u16(rows)
		columns: u16(columns)
		width: u16(width)
		height: u16(height)
	}
	// Darwin's encoded request has its high bit set and its header macro is a
	// signed int. Cast through u32 so conversion to the wrapper's u64 does not
	// sign-extend it; Linux/Vinix requests are preserved by the same cast.
	return desktop_ioctl(fd, u64(u32(C.TIOCSWINSZ)), &size) == 0
}

fn desktop_write(fd int, buffer voidptr, count u64) i64 {
	// vlib's POSIX write declaration returns int, as read's does. A terminal
	// only ever sends a typed line; refuse a count that could truncate.
	if count > 0x7fffffff {
		return -1
	}
	return i64(C.write(fd, buffer, uint(count)))
}

// Exact pipe I/O for compositor/application messages. Unlike device reads,
// pipes may legally return a short count; a protocol frame is complete only
// after every byte has crossed.
fn desktop_read_all(fd int, buffer voidptr, count u64) bool {
	mut done := u64(0)
	for done < count {
		got := desktop_read(fd, unsafe { voidptr(&u8(buffer) + done) }, count - done)
		if got > 0 {
			done += u64(got)
			continue
		}
		if got < 0 && C.errno == C.EINTR {
			continue
		}
		// Native-app responses use nonblocking pipes. A response can be larger
		// than the pipe, so let its writer run and continue draining instead of
		// entering the kernel's contended reader/writer sleep path.
		if got < 0 && (C.errno == C.EAGAIN || C.errno == C.EWOULDBLOCK) {
			desktop_sleep_ms(1)
			continue
		}
		return false
	}
	return true
}

enum AppPipeTransfer {
	complete
	timed_out
	failed
}

// Both compositor-side application pipes are nonblocking. Distinguish a live
// pipe that stalled from EOF, an invalid descriptor or a clock failure.
fn desktop_app_pipe_transfer(fd int, buffer voidptr, count u64, timeout_ms int, writing bool) AppPipeTransfer {
	start := desktop_monotonic_ms()
	if start == ~u64(0) || timeout_ms < 0 || u64(timeout_ms) > ~u64(0) - start {
		return .failed
	}
	mut deadline := start + u64(timeout_ms)
	mut last_check := start
	mut retried_after_pause := false
	mut done := u64(0)
	for done < count {
		position := unsafe { voidptr(&u8(buffer) + done) }
		got := if writing { desktop_write(fd, position, count - done) } else { desktop_read(fd, position, count - done) }
		io_error := if got < 0 { C.errno } else { 0 }
		if got > 0 {
			done += u64(got)
			if done == count { return .complete }
		} else if got == 0 || io_error !in [C.EINTR, C.EAGAIN, C.EWOULDBLOCK]! {
			return .failed
		}
		// With a zero deadline, consume any bytes already available.
		if timeout_ms > 0 || got < 0 {
			now := desktop_monotonic_ms()
			if now == ~u64(0) || now < last_check { return .failed }
			if now >= deadline {
				// A large scheduling gap, such as a paused VM, can use up one
				// deadline without letting the child run. Give it one retry.
				if retried_after_pause || now - last_check <= u64(timeout_ms) + 1000
					|| u64(timeout_ms) > ~u64(0) - now {
					return .timed_out
				}
				deadline = now + u64(timeout_ms)
				retried_after_pause = true
			}
			last_check = now
		}
		if got < 0 && io_error != C.EINTR {
			desktop_sleep_ms(1)
		}
	}
	return .complete
}

fn desktop_write_all(fd int, buffer voidptr, count u64) bool {
	mut done := u64(0)
	for done < count {
		wrote := desktop_write(fd, unsafe { voidptr(&u8(buffer) + done) }, count - done)
		if wrote > 0 {
			done += u64(wrote)
			continue
		}
		if wrote < 0 && C.errno == C.EINTR {
			continue
		}
		if wrote < 0 && (C.errno == C.EAGAIN || C.errno == C.EWOULDBLOCK) {
			desktop_sleep_ms(1)
			continue
		}
		return false
	}
	return true
}

fn desktop_wifi_ctl_available() bool {
	return C.access(c'/usr/bin/wifi-ctl', C.X_OK) == 0 && C.access(c'/dev/wlan0', C.F_OK) == 0
}

fn desktop_run_wifi_ctl(command &char, request []u8) int {
	mut input := [2]i32{}
	if request.len != 0 {
		if C.pipe(&input[0]) != 0 {
			return -1
		}
		// The complete fixed-size request fits in a pipe. Fill it before
		// forking, while the read end is open even if exec would fail.
		ok := desktop_set_cloexec(input[0], true) && desktop_set_cloexec(input[1], true)
			&& desktop_write_all(input[1], request.data, u64(request.len))
		C.close(input[1])
		if !ok {
			C.close(input[0])
			return -1
		}
	}
	args := [c'/usr/bin/wifi-ctl', command, &char(unsafe { nil })]!
	pid := C.fork()
	if pid == 0 {
		if request.len != 0 {
			if input[0] == 0 {
				if !desktop_set_cloexec(input[0], false) { C._exit(126) }
			} else {
				if C.dup2(input[0], 0) < 0 { C._exit(126) }
				C.close(input[0])
			}
		}
		unsafe { C.execve(args[0], &&char(&args[0]), &&char(voidptr(C.environ))) }
		C._exit(127)
	}
	if request.len != 0 { C.close(input[0]) }
	return desktop_wait_child(pid)
}

fn desktop_set_nonblocking(fd int, enabled bool) bool {
	flags := C.fcntl(fd, C.F_GETFL)
	if flags < 0 {
		return false
	}
	next := if enabled { flags | C.O_NONBLOCK } else { flags & ~C.O_NONBLOCK }
	return C.fcntl(fd, C.F_SETFL, next) == 0
}

fn desktop_set_cloexec(fd int, enabled bool) bool {
	flags := C.fcntl(fd, C.F_GETFD)
	if flags < 0 {
		return false
	}
	next := if enabled { flags | C.FD_CLOEXEC } else { flags & ~C.FD_CLOEXEC }
	return C.fcntl(fd, C.F_SETFD, next) == 0
}

fn desktop_ignore_broken_pipe() {
	unsafe { C.signal(C.SIGPIPE, C.SIG_IGN) }
}

// What the session should do once it has finished tearing itself down.
enum PowerAction {
	keep_running
	reload_desktop
	restart
	power_off
	halt
}

// The commands reboot(2) accepts, as <sys/reboot.h> names them.
const reboot_restart = u32(0x01234567)
const reboot_power_off = u32(0x4321fedc)
const reboot_halt = u32(0xcdef0123)

// The signal number a power signal arrived as, written by the handler and read
// by the compositor loop. A handler runs between two instructions of whatever
// the loop was doing, so it may do nothing but this store.
__global desktop_power_signal = int(0)

// Whether the login service started this desktop for a user (main.v). Its
// session channel then has to survive the compositor replacing itself.
__global desktop_managed_session = false

// The signal number arrives in a C `int`, which V's own `int` is wider than.
fn desktop_power_signal_handler(signal i32) {
	desktop_power_signal = signal
}

// busybox reboot, poweroff and halt do not call reboot(2) themselves unless
// they are given -f: they sync, signal PID 1, and leave the machine to init.
// The desktop image's supervising init forwards those signals here. Their
// meanings are the ones busybox init gives them, which is what busybox halt
// sends them for.
fn desktop_install_power_signals() {
	unsafe {
		handler := voidptr(desktop_power_signal_handler)
		C.signal(C.SIGHUP, handler) // replace this desktop binary
		C.signal(C.SIGTERM, handler) // reboot
		C.signal(C.SIGUSR2, handler) // poweroff
		C.signal(C.SIGUSR1, handler) // halt
	}
}

// The power action a signal asked for since this was last called, consuming it.
fn desktop_pending_power_action() PowerAction {
	signal := desktop_power_signal
	if signal == 0 {
		return .keep_running
	}
	desktop_power_signal = 0
	if signal == C.SIGHUP {
		return .reload_desktop
	}
	if signal == C.SIGUSR1 {
		return .halt
	}
	if signal == C.SIGUSR2 {
		return .power_off
	}
	return .restart
}

// The desktop image's init supervises the compositor instead of replacing
// itself with it. Mark that child as the system session so its power menu still
// takes the machine down; a desktop launched manually from a shell remains an
// ordinary process and returns to that shell when its session ends.
fn desktop_is_system_session() bool {
	return C.getpid() == 1 || C.getenv(c'VINIX_SYSTEM_SESSION') != unsafe { nil }
}

// A self-hosted build marks the rest of this boot as a development session
// before asking PID 1 to replace the compositor. The Terminal that issued the
// command belongs to the old compositor, so the replacement uses this marker
// to restore a useful development window automatically.
fn desktop_is_development_session() bool {
	return C.access(c'/run/vinix-desktop-development', 0) == 0
}

// Replace the supervised compositor without changing its PID. Vinix ties
// framebuffer graphics mode to the owning process rather than to an open file
// descriptor, so exec-in-place keeps the kernel console from repainting its
// boot log between the old and new program images. The caller has already
// stopped every application and closed its devices before entering here.
fn desktop_exec_replacement() {
	argv := [c'/usr/bin/vinix-desktop', &char(unsafe { nil })]
	home_entry := 'HOME=${desktop_home}'
	defer { unsafe { argv.free(); home_entry.free() } }
	mut envp := [c'PATH=/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin', &char(home_entry.str),
		c'TERM=linux', &char(desktop_user_entry.str), &char(desktop_logname_entry.str), &char(desktop_shell_entry.str),
		c'LD_LIBRARY_PATH=/usr/lib:/usr/lib/xorg/modules',
		c'LIBGL_DRIVERS_PATH=/usr/lib/xorg/modules/dri:/usr/lib/dri',
		&char(desktop_runtime_entry.str), &char(desktop_config_entry.str),
		&char(desktop_cache_entry.str), &char(desktop_data_entry.str), &char(desktop_state_entry.str), c'SSL_CA_CERT_FILE=/etc/ssl/certs/ca-certificates.crt']
	defer { unsafe { envp.free() } }
	envp.flags |= .noslices
	if desktop_is_system_session() {
		envp << c'VINIX_SYSTEM_SESSION=1'
	}
	if desktop_managed_session {
		loginchannel.prepare_replacement() or {
			message := err.msg()
			eprintln(message)
			unsafe { message.free(); err.free() }
			return
		}
		envp << c'VINIX_SESSION_FD=3'
	}
	envp << &char(unsafe { nil })
	C.execve(argv[0], argv.data, envp.data)
	if desktop_managed_session {
		// A failed replacement keeps running this compositor. Restore CLOEXEC
		// before it can launch another application with the manager capability.
		loginchannel.inherited() or {
			message := err.msg()
			eprintln(message)
			unsafe { message.free(); err.free() }
		}
	}
	eprintln('vinix-desktop: could not execute the replacement desktop')
}

// Hand the machine to the kernel. reboot(2) only returns when it refuses, so
// everything the session wanted to finish must already be done.
fn desktop_power_apply(action PowerAction) {
	mut command := u32(0)
	match action {
		.keep_running, .reload_desktop { return }
		.restart { command = reboot_restart }
		.power_off { command = reboot_power_off }
		.halt { command = reboot_halt }
	}
	C.sync()
	if C.reboot(command) != 0 {
		eprintln('vinix-desktop: the kernel refused the power request')
	}
}

// Where the kernel takes the word that puts the machine to sleep.
const desktop_sleep_path = '/sys/power/state'

// Put the machine to sleep. The write returns when it is awake again, so this
// does too: with 0, or with the errno the request failed with. Nothing about
// the session is undone or has to be redone around it.
fn desktop_system_sleep() int {
	return desktop_sleep_through(desktop_sleep_path)
}

// One open and one write of one word. A failed write is not tried again: by
// then the machine may have slept and woken, and a second `mem` would put it
// back to sleep under whoever had just woken it.
fn desktop_sleep_through(path string) int {
	mut fd := -1
	for _ in 0 .. 4 {
		fd = C.open(&char(path.str), C.O_WRONLY | C.O_CLOEXEC)
		if fd >= 0 || C.errno != C.EINTR {
			break
		}
	}
	if fd < 0 {
		return if C.errno != 0 { C.errno } else { C.EIO }
	}
	word := 'mem\n'
	written := desktop_write(fd, word.str, u64(word.len))
	mut failure := 0
	if written < 0 {
		failure = if C.errno != 0 { C.errno } else { C.EIO }
	} else if written != word.len {
		failure = C.EIO
	}
	C.close(fd)
	return failure
}

// A native application is another invocation of the desktop executable via a
// per-app symlink. Vinix records the exec path as the process name, so these
// are distinct `vinix-files`, `vinix-terminal`, ... processes even though the
// immutable program image is shared on disk.
struct SpawnedAppProcess {
	pid        int
	to_child   int
	from_child int
}

// Copy configured APK paths before fork, then keep each entry alive until exec
// has received it. Other applications keep the normal isolated environment.
fn desktop_roblox_environment(enabled bool, name string) string {
	if enabled {
		value := C.getenv(&char(name.str))
		if value != unsafe { nil } && unsafe { value[0] } != 0 {
			path := unsafe { cstring_to_vstring(value) }
			defer { unsafe { path.free() } }
			return '${name}=${path}'
		}
	}
	return ''
}

// language is the DesktopLanguage code the app starts in; each request then
// brings the current one with the rest of the desktop's settings. extended is
// what the compositor draws beyond the request header's feature byte.
fn desktop_spawn_app(path string, app_name string, tz_offset i64, language string, standalone bool, status_path string,
	extended u32) ?SpawnedAppProcess {
	if C.access(&char(path.str), C.X_OK) != 0 {
		return none
	}
	// C pipe descriptors are always 32-bit even when V3's `int` is 64-bit.
	mut request := [2]i32{}
	mut response := [2]i32{}
	if C.pipe(&request[0]) != 0 {
		return none
	}
	if C.pipe(&response[0]) != 0 {
		C.close(request[0])
		C.close(request[1])
		return none
	}
	desktop_set_cloexec(request[0], true)
	desktop_set_cloexec(request[1], true)
	desktop_set_cloexec(response[0], true)
	desktop_set_cloexec(response[1], true)
	// Keep compositor I/O nonblocking for request and response deadlines.
	// Large responses also make progress without two kernel pipe sleepers.
	if !desktop_set_nonblocking(response[0], true)
		|| !desktop_set_nonblocking(response[1], true)
		|| !desktop_set_nonblocking(request[1], true) {
		C.close(request[0])
		C.close(request[1])
		C.close(response[0])
		C.close(response[1])
		return none
	}

	mode_arg := '--vinix-app=${app_name}'
	request_arg := '--request-fd=${request[0]}'
	response_arg := '--response-fd=${response[1]}'
	tz_arg := '--app-tz=${tz_offset}'
	language_arg := '--app-lang=${language}'
	// What this compositor draws beyond the request header's feature byte:
	// app_extended, which app_process_options reads back.
	extended_arg := '--app-extended=${extended}'
	// Multicall desktop clients need the app selector and pipe options. Office
	// clients treat argv[1] as a document path, so pass their pipes in envp.
	argv := if standalone {
		[&char(path.str), &char(unsafe { nil })]
	} else {
		[&char(path.str), &char(mode_arg.str), &char(request_arg.str), &char(response_arg.str),
			&char(tz_arg.str), &char(language_arg.str), &char(extended_arg.str), &char(unsafe { nil })]
	}
	path_entry := 'PATH=${desktop_command_path}'
	home_entry := 'HOME=${desktop_home}'
	request_env := 'VINIX_REQUEST_FD=${request[0]}'
	response_env := 'VINIX_RESPONSE_FD=${response[1]}'
	// Native clients use the same personal storage folder as their compositor.
	// Keep HOME's existing command environment; the application-specific value
	// avoids resolving the profile again after it changes while a window opens.
	user_home_env := 'VINIX_USER_HOME=${desktop_user_home}'
	defer { unsafe { home_entry.free(); user_home_env.free() } }
	roblox_apk_env := desktop_roblox_environment(app_name == 'vinix-roblox', 'VINIX_ROBLOX_APK')
	roblox_split_env := desktop_roblox_environment(app_name == 'vinix-roblox', 'VINIX_ROBLOX_SPLIT_APKS')
	defer {
		unsafe {
			roblox_apk_env.free()
			roblox_split_env.free()
		}
	}
	mut envp := [&char(path_entry.str), &char(home_entry.str), &char(user_home_env.str), c'TERM=dumb', &char(desktop_user_entry.str),
		&char(desktop_logname_entry.str), &char(desktop_shell_entry.str), &char(desktop_runtime_entry.str), &char(desktop_config_entry.str), &char(desktop_cache_entry.str), &char(desktop_data_entry.str), &char(desktop_state_entry.str),
		if app_name == 'vinix-ios-ppsspp' { c'LD_LIBRARY_PATH=/usr/lib/vinix/ios-gles:/usr/lib' } else { c'LD_LIBRARY_PATH=/usr/lib:/usr/lib/xorg/modules' },
		if app_name == 'vinix-ios-ppsspp' { c'LIBGL_DRIVERS_PATH=/usr/lib/vinix/ios-gles/dri' } else { c'LIBGL_DRIVERS_PATH=/usr/lib/xorg/modules/dri:/usr/lib/dri' },
		c'SSL_CA_CERT_FILE=/etc/ssl/certs/ca-certificates.crt']
	unsafe { envp.flags |= .noslices }
	if roblox_apk_env.len > 0 {
		envp << &char(roblox_apk_env.str)
	}
	if roblox_split_env.len > 0 {
		envp << &char(roblox_split_env.str)
	}
	if app_name in ['vinix-ios-calculator', 'vinix-ios-2048', 'vinix-ios-ppsspp'] {
		trace := C.getenv(c'VINIX_IOS_TRACE')
		if trace != unsafe { nil } && unsafe { trace[0] == 49 && trace[1] == 0 } {
			envp << c'VINIX_IOS_TRACE=1'
		}
	}
	if standalone {
		envp << &char(request_env.str)
		envp << &char(response_env.str)
	}
	// Taskbar progress and badges; inherited by anything the app starts.
	status_env := '${taskbar_status_env}=${status_path}'
	if status_path.len > 0 {
		envp << &char(status_env.str)
	}
	envp << &char(unsafe { nil })

	pid := C.fork()
	if pid < 0 {
		C.close(request[0])
		C.close(request[1])
		C.close(response[0])
		C.close(response[1])
		unsafe {
			mode_arg.free()
			request_arg.free()
			response_arg.free()
			tz_arg.free()
			language_arg.free()
			extended_arg.free()
			path_entry.free()
			request_env.free()
			response_env.free()
			status_env.free()
			argv.free()
			envp.free()
		}
		return none
	}
	if pid == 0 {
		// Do not lend the app the compositor's framebuffer, pointer, or any
		// existing app channels. The two protocol ends are the only descriptors
		// above stderr that survive exec.
		for fd := 3; fd < 4096; fd++ {
			if fd != request[0] && fd != response[1] {
				C.close(fd)
			}
		}
		desktop_set_cloexec(request[0], false)
		desktop_set_cloexec(response[1], false)
		C.execve(&char(path.str), argv.data, envp.data)
		C._exit(127)
	}

	C.close(request[0])
	C.close(response[1])
	unsafe {
		mode_arg.free()
		request_arg.free()
		response_arg.free()
		tz_arg.free()
		language_arg.free()
		extended_arg.free()
		path_entry.free()
		request_env.free()
		response_env.free()
		status_env.free()
		argv.free()
		envp.free()
	}
	return SpawnedAppProcess{
		pid: pid
		to_child: int(request[1])
		from_child: int(response[0])
	}
}

// Reap one child and preserve the wait status so callers handling a failure can
// report whether it exited normally or died from a signal.
fn desktop_wait_child(pid int) int {
	if pid <= 0 {
		return -1
	}
	mut status := i32(0)
	for {
		waited := C.waitpid(pid, &status, 0)
		if waited == pid {
			return status
		}
		if waited < 0 && C.errno != C.EINTR {
			return -1
		}
	}
	return -1
}

struct AppChildStatus {
	running bool
	status  int = -1
}

// Only a live child confirmed by waitpid may be signalled. Preserve a status
// already published by the kernel, before compositor cleanup can replace it.
fn desktop_poll_app_child(pid int, timeout_ms u64) AppChildStatus {
	if pid <= 0 { return AppChildStatus{} }
	start := desktop_monotonic_ms()
	mut status := i32(0)
	for {
		waited := C.waitpid(pid, &status, C.WNOHANG)
		if waited == pid { return AppChildStatus{status: status} }
		if waited < 0 {
			if C.errno == C.EINTR { continue }
			return AppChildStatus{}
		}
		now := desktop_monotonic_ms()
		if start == ~u64(0) || now == ~u64(0) || now < start || now - start >= timeout_ms {
			return AppChildStatus{running: true}
		}
		desktop_sleep_ms(1)
	}
	return AppChildStatus{}
}

fn desktop_signal_name(signal int) string {
	return match signal {
		1 { 'SIGHUP' }
		2 { 'SIGINT' }
		3 { 'SIGQUIT' }
		4 { 'SIGILL' }
		5 { 'SIGTRAP' }
		6 { 'SIGABRT' }
		7 { 'SIGBUS' }
		8 { 'SIGFPE' }
		9 { 'SIGKILL' }
		10 { 'SIGUSR1' }
		11 { 'SIGSEGV' }
		12 { 'SIGUSR2' }
		13 { 'SIGPIPE' }
		14 { 'SIGALRM' }
		15 { 'SIGTERM' }
		24 { 'SIGXCPU' }
		25 { 'SIGXFSZ' }
		31 { 'SIGSYS' }
		else { 'unknown signal' }
	}
}

fn desktop_log_app_exit(name string, pid int, status int) {
	if status < 0 {
		eprintln('vinix-desktop: ${name} (pid ${pid}) stopped; wait status unavailable')
		return
	}
	signal := status & 0x7f
	if signal != 0 && signal != 0x7f {
		eprintln('vinix-desktop: ${name} (pid ${pid}) stopped with ${desktop_signal_name(signal)} (signal ${signal})')
		return
	}
	eprintln('vinix-desktop: ${name} (pid ${pid}) exited with status ${(status >> 8) & 0xff}')
}

struct SpawnedWineHost {
	pid    int
	input  int
	status int
	health int = -1
}

struct SpawnedNativeSurface {
	pid   int
	input int
}

// Start a native Vinix surface client. The child receives compositor input on
// stdin and publishes XRGB frames at VINIX_SURFACE_PATH. Deliberately omit all
// X11 and Wayland environment variables: this is the native window-system ABI.
fn desktop_spawn_native_surface(path string, first_argument string, second_argument string, surface_path string, width int, height int) ?SpawnedNativeSurface {
	if C.access(&char(path.str), C.X_OK) != 0 || width <= 0 || height <= 0 {
		return none
	}
	mut input := [2]i32{}
	if C.pipe(&input[0]) != 0 {
		return none
	}
	desktop_set_cloexec(input[0], true)
	desktop_set_cloexec(input[1], true)

	argv := [&char(path.str), &char(first_argument.str), &char(second_argument.str),
		&char(unsafe { nil })]
	path_entry := 'PATH=${desktop_command_path}'
	home_entry := 'HOME=${desktop_home}'
	surface_entry := 'VINIX_SURFACE_PATH=${surface_path}'
	width_entry := 'VINIX_SURFACE_WIDTH=${width}'
	height_entry := 'VINIX_SURFACE_HEIGHT=${height}'
	mut envp := [&char(path_entry.str), &char(home_entry.str), c'TERM=dumb', &char(desktop_user_entry.str), &char(desktop_logname_entry.str),
		&char(desktop_shell_entry.str), &char(desktop_runtime_entry.str), &char(desktop_config_entry.str), &char(desktop_cache_entry.str), &char(desktop_data_entry.str), &char(desktop_state_entry.str), c'LD_LIBRARY_PATH=/usr/lib', c'LIBGL_DRIVERS_PATH=/usr/lib/dri',
		c'EGL_PLATFORM=surfaceless', c'SSL_CA_CERT_FILE=/etc/ssl/certs/ca-certificates.crt',
		// jemalloc's background thread never makes progress here. Native
		// Blender links libjemalloc directly, and with the thread enabled the
		// process stops dead after its EGL context is created: three minutes
		// of held time with the CPU column stuck at 0:00 and {jemalloc_bg_thd}
		// the only thread left to show for it. That is a block, not slow
		// software rendering, and no amount of waiting clears it. LWJGL's copy
		// of the same allocator broke Minecraft in its own way (a821af83), so
		// this is the second thing jemalloc has cost us on Vinix.
		c'MALLOC_CONF=background_thread:false']
	// QEMU exposes only simpledrm, so select the packaged software renderer
	// explicitly. Preserve Mesa's native Asahi selection on Vinix hardware.
	if C.access(c'/dev/dri/renderD128', C.R_OK | C.W_OK) != 0 {
		envp << c'LIBGL_ALWAYS_SOFTWARE=1'
		// Not GALLIUM_DRIVER=llvmpipe. That names a pipe driver for Mesa's
		// pipe loader to open as gallium-pipe/pipe_llvmpipe.so, and the only
		// one staged is pipe_swrast.so -- so it asks for a file that is not
		// there and eglInitialize returns EGL_NOT_INITIALIZED. The failure
		// surfaces as "libEGL warning: egl: failed to create dri2 screen",
		// which names neither the variable nor the driver. Measured on this
		// image: software alone initialises EGL 1.5, adding this one fails,
		// and MESA_LOADER_DRIVER_OVERRIDE below is harmless either way.
		envp << c'MESA_LOADER_DRIVER_OVERRIDE=swrast'
		envp << c'MESA_SHADER_CACHE_DISABLE=true'
	}
	envp << &char(surface_entry.str)
	envp << &char(width_entry.str)
	envp << &char(height_entry.str)
	envp << &char(unsafe { nil })

	pid := C.fork()
	if pid < 0 {
		C.close(input[0])
		C.close(input[1])
		unsafe {
			path_entry.free()
			surface_entry.free()
			width_entry.free()
			height_entry.free()
			argv.free()
			envp.free()
		}
		return none
	}
	if pid == 0 {
		C.dup2(input[0], C.STDIN_FILENO)
		C.close(input[0])
		C.close(input[1])
		C.execve(&char(path.str), argv.data, envp.data)
		C._exit(127)
	}
	C.close(input[0])
	unsafe {
		path_entry.free()
		surface_entry.free()
		width_entry.free()
		height_entry.free()
		argv.free()
		envp.free()
	}
	return SpawnedNativeSurface{
		pid: pid
		input: int(input[1])
	}
}

// Start the native Xvfb/Wine bridge with a private input pipe. The application
// process retains only the write end; the host receives it as stdin and owns
// every X11 and translated Wine child for the lifetime of the Vinix window.
fn desktop_hosted_x11_root() ?string {
	uid := u32(C.geteuid())
	fd := x11auth.host_root(c'/', uid, 0, true)
	if fd < 0 { return none }
	C.close(fd)
	return if uid == 0 { '/run/vinix-hosted-x11'.clone() } else { '/run/user/${uid}/vinix-hosted-x11' }
}

fn desktop_spawn_wine_host(directory string, width int, height int, command string, fill_surface bool, game_input bool, obs_capture bool) ?SpawnedWineHost {
	return desktop_spawn_x11_command(directory, width, height, command, []string{}, false, fill_surface, game_input, obs_capture)
}

// Arguments are an execve vector all the way through the host. Package IDs and
// documents never pass through a shell, command string or wrapper executable.
fn desktop_spawn_x11_command(directory string, width int, height int, command string, arguments []string, literal bool, fill_surface bool, game_input bool, obs_capture bool) ?SpawnedWineHost {
	return desktop_spawn_x11_program('/usr/bin/vinix-wine-host', directory, width, height, command, arguments, literal, fill_surface, game_input, obs_capture)
}

fn desktop_spawn_x11_program(host string, directory string, width int, height int, command string, arguments []string, literal bool, fill_surface bool, game_input bool, obs_capture bool) ?SpawnedWineHost {
	if C.access(&char(host.str), C.X_OK) != 0 || C.access(&char(command.str), C.X_OK) != 0 {
		return none
	}
	mut input := [2]i32{}
	if C.pipe(&input[0]) != 0 {
		return none
	}
	desktop_set_cloexec(input[0], true)
	desktop_set_cloexec(input[1], true)
	// Diagnostics may be unavailable without preventing the window from opening.
	mut report := [i32(-1), -1]!
	if C.pipe(&report[0]) == 0 {
		if !desktop_set_cloexec(report[0], true) || !desktop_set_cloexec(report[1], true)
			|| !desktop_set_nonblocking(report[0], true) || !desktop_set_nonblocking(report[1], true) {
			C.close(report[0])
			C.close(report[1])
			report = [i32(-1), -1]!
		}
	}
	report_entry := 'VINIX_X11_STATUS_FD=${report[1]}'
	defer { unsafe { report_entry.free() } }
	mut health := [i32(-1), -1]!
	if C.socketpair(C.AF_UNIX, C.SOCK_STREAM, 0, unsafe { &health[0] }) == 0 {
		if !desktop_set_cloexec(health[0], true) || !desktop_set_cloexec(health[1], true)
			|| !desktop_set_nonblocking(health[0], true) || !desktop_set_nonblocking(health[1], true) {
			C.close(health[0])
			C.close(health[1])
			health = [i32(-1), -1]!
		}
	}
	health_entry := 'VINIX_X11_HEALTH_FD=${health[1]}'
	defer { unsafe { health_entry.free() } }

	display_name := ':${1000 + C.getpid() % 60000}'
	geometry := '${width}x${height}x24'
	// Beside the surface directory rather than inside it: the host makes that
	// directory itself, after this log has to be open.
	log_path := '${directory}.log'
	mut argv := [&char(host.str), &char(display_name.str), &char(directory.str), &char(geometry.str)]
	if literal { argv << c'--package' }
	argv << &char(command.str)
	for argument in arguments { argv << &char(argument.str) }
	if !literal && obs_capture {
		argv << c'--obs'
	} else if !literal && fill_surface {
		argv << c'--fill'
	} else if !literal && game_input {
		argv << c'--game-input'
	}
	argv << &char(unsafe { nil })
	path_entry := 'PATH=${desktop_command_path}'
	home_entry := 'HOME=${desktop_home}'
	roblox_apk_env := desktop_roblox_environment(command == '/usr/bin/run-roblox-client', 'VINIX_ROBLOX_APK')
	roblox_split_env := desktop_roblox_environment(command == '/usr/bin/run-roblox-client', 'VINIX_ROBLOX_SPLIT_APKS')
	defer {
		unsafe {
			roblox_apk_env.free()
			roblox_split_env.free()
		}
	}
	mut envp := [&char(path_entry.str), &char(home_entry.str), c'TERM=dumb', &char(desktop_user_entry.str), &char(desktop_logname_entry.str),
		&char(desktop_shell_entry.str), &char(desktop_runtime_entry.str), &char(desktop_config_entry.str), &char(desktop_cache_entry.str), &char(desktop_data_entry.str), &char(desktop_state_entry.str), c'LD_LIBRARY_PATH=/usr/lib:/usr/lib/xorg/modules',
		c'LIBGL_DRIVERS_PATH=/usr/lib/xorg/modules/dri:/usr/lib/dri']
	if report[1] >= 0 { envp << &char(report_entry.str) }
	if health[1] >= 0 {
		envp << &char(health_entry.str)
		envp << c'VINIX_X11_CLIENT_PING=1'
	}
	if roblox_apk_env.len > 0 {
		envp << &char(roblox_apk_env.str)
	}
	if roblox_split_env.len > 0 {
		envp << &char(roblox_split_env.str)
	}
	envp << &char(unsafe { nil })

	pid := C.fork()
	if pid < 0 {
		C.close(input[0])
		C.close(input[1])
		if report[0] >= 0 { C.close(report[0]); C.close(report[1]) }
		if health[0] >= 0 { C.close(health[0]); C.close(health[1]) }
		unsafe {
			display_name.free()
			geometry.free()
			log_path.free()
			path_entry.free()
			home_entry.free()
			argv.free()
			envp.free()
		}
		return none
	}
	if pid == 0 {
		C.dup2(input[0], C.STDIN_FILENO)
		C.close(input[0])
		C.close(input[1])
		if report[0] >= 0 {
			C.close(report[0])
			desktop_set_cloexec(report[1], false)
		}
		if health[0] >= 0 {
			C.close(health[0])
			desktop_set_cloexec(health[1], false)
		}
		// A hosted application's diagnostics belong in a file beside its
		// framebuffer, not on the system console: the desktop owns the screen
		// the console writes to, and a browser is talkative enough that
		// rendering its warnings as console text costs more than running it.
		// The parent was validated before this fresh launch. Never follow or
		// truncate a previous diagnostic file, even inside the private parent.
		log_fd := C.open(&char(log_path.str), C.O_WRONLY | C.O_CREAT | C.O_EXCL | C.O_NOFOLLOW | C.O_CLOEXEC, 0o600)
		if log_fd < 0 { C._exit(126) }
		if log_fd >= 0 {
			C.dup2(log_fd, C.STDOUT_FILENO)
			C.dup2(log_fd, C.STDERR_FILENO)
			if log_fd > C.STDERR_FILENO {
				C.close(log_fd)
			}
		}
		C.execve(&char(host.str), argv.data, envp.data)
		C._exit(127)
	}
	C.close(input[0])
	if report[1] >= 0 { C.close(report[1]) }
	if health[1] >= 0 { C.close(health[1]) }
	unsafe {
		display_name.free()
		geometry.free()
		log_path.free()
		path_entry.free()
		home_entry.free()
		argv.free()
		envp.free()
	}
	return SpawnedWineHost{
		pid: pid
		input: int(input[1])
		status: int(report[0])
		health: int(health[0])
	}
}

// Activity Monitor signals arbitrary processes without waiting or reaping them.
// Reject init and the special kill() PIDs that would signal entire groups.
fn desktop_kill_process(pid int) bool {
	return pid > 1 && C.kill(pid, C.SIGKILL) == 0
}

fn desktop_terminate_child(pid int) int {
	if pid <= 0 {
		return -1
	}
	mut status := i32(0)
	if C.waitpid(pid, &status, C.WNOHANG) == pid {
		return status
	}
	C.kill(pid, C.SIGTERM)
	return desktop_wait_child(pid)
}

// True once the child has exited, so the terminal can say so.
fn desktop_child_exited(pid int) bool {
	mut status := i32(0)
	return C.waitpid(pid, &status, C.WNOHANG) == pid
}

fn desktop_opendir(path string) voidptr {
	return C.opendir(&char(path.str))
}

// Keep the file browser's bounded iteration without requiring a copied
// dirent layout. vlib declares d_name; file type is obtained by stat below.
fn desktop_readdir(dir voidptr, mut name []u8) bool {
	if name.len == 0 {
		return false
	}
	entry := C.readdir(dir)
	if entry == unsafe { nil } {
		return false
	}
	mut i := 0
	for i + 1 < name.len && i < 255 && entry.d_name[i] != 0 {
		name[i] = u8(entry.d_name[i])
		i++
	}
	name[i] = 0
	return true
}

fn desktop_closedir(dir voidptr) {
	if dir != unsafe { nil } { C.closedir(dir) }
}

struct DesktopFileInfo {
	size     u64
	is_dir   bool
	modified i64
}

// What a disk inventory needs from one directory entry. The identity pair is
// what answers "have I already counted these bytes": a file reached through a
// second hard link, or a directory reached through a second path, has the same
// device and inode as the first time it was seen.
struct DesktopNodeInfo {
	size    u64
	is_dir  bool
	is_file bool
	links   u64
	device  u64
	inode   u64
}

fn desktop_stat(path string) ?DesktopFileInfo {
	// libc fills this synchronous stack buffer; its address never escapes.
	mut info := C.stat{}
	if !desktop_fill_stat(path, unsafe { &info }) {
		return none
	}
	return DesktopFileInfo{
		size:     u64(info.st_size)
		is_dir:   (u32(info.st_mode) & u32(C.S_IFMT)) == u32(C.S_IFDIR)
		modified: i64(info.st_mtime)
	}
}

// Borrow a typed pointer across V's generic voidptr libc declaration without
// promoting the caller's local stat buffer to a permanent heap allocation.
fn desktop_fill_stat(path string, info &C.stat) bool {
	return unsafe { C.stat(&char(path.str), info) } == 0
}

fn desktop_fill_fstat(fd int, info &C.stat) bool {
	return unsafe { C.fstat(fd, info) } == 0
}

fn desktop_fill_fstatat(dirfd int, path string, info &C.stat, flags int) bool {
	return unsafe { C.fstatat(dirfd, &char(path.str), info, flags) } == 0
}

// lstat, so a symbolic link is reported as the link and not as whatever it
// points at. An inventory that followed one would count the target's bytes
// again under a second name, and a link into an ancestor would never finish.
fn desktop_lstat(path string) ?DesktopNodeInfo {
	mut info := C.stat{}
	if unsafe { C.lstat(&char(path.str), &info) } != 0 {
		return none
	}
	kind := u32(info.st_mode) & u32(C.S_IFMT)
	return DesktopNodeInfo{
		size: u64(info.st_size)
		is_dir: kind == u32(C.S_IFDIR)
		is_file: kind == u32(C.S_IFREG)
		links: u64(info.st_nlink)
		device: u64(info.st_dev)
		inode: u64(info.st_ino)
	}
}

struct PosixDeviceIO {}

fn device_errno(value int) DeviceError {
	return match value {
		C.ENOENT, C.ENODEV, C.ENXIO { .unavailable }
		C.EACCES, C.EPERM, C.EROFS { .permission }
		C.EINTR { .interrupted }
		else { .io }
	}
}

fn (mut io PosixDeviceIO) open(path string, writable bool) (int, DeviceError) {
	mode := if writable { C.O_RDWR } else { C.O_RDONLY }
	fd := C.open(&char(path.str), mode | C.O_NONBLOCK | C.O_CLOEXEC)
	if fd < 0 {
		return fd, device_errno(C.errno)
	}
	return fd, DeviceError.none
}

fn (mut io PosixDeviceIO) read(fd int, mut buffer []u8) (int, DeviceError) {
	count := C.read(fd, buffer.data, uint(buffer.len))
	if count < 0 {
		return count, device_errno(C.errno)
	}
	return count, DeviceError.none
}

fn (mut io PosixDeviceIO) write(fd int, buffer []u8) (int, DeviceError) {
	count := C.write(fd, buffer.data, uint(buffer.len))
	if count < 0 {
		return count, device_errno(C.errno)
	}
	return count, DeviceError.none
}

fn (mut io PosixDeviceIO) ioctl(fd int, request u64, mut buffer []u8) DeviceError {
	result := if buffer.len > 0 {
		desktop_ioctl(fd, request, buffer.data)
	} else {
		desktop_ioctl(fd, request, unsafe { nil })
	}
	if result < 0 {
		return device_errno(C.errno)
	}
	return .none
}

fn (mut io PosixDeviceIO) close(fd int) DeviceError {
	if C.close(fd) < 0 {
		return device_errno(C.errno)
	}
	return .none
}

fn (mut io PosixDeviceIO) is_character(fd int) (bool, DeviceError) {
	mut info := C.stat{}
	if C.fstat(fd, &info) < 0 {
		return false, device_errno(C.errno)
	}
	return (u32(info.st_mode) & u32(C.S_IFMT)) == u32(C.S_IFCHR), DeviceError.none
}

// The DeviceIO for real files. A PosixDeviceIO handed to a function that
// takes the interface is boxed on the heap at each call, and nothing frees
// the box; this one is made once and passed as it is.
__global posix_device_io = DeviceIO(PosixDeviceIO{})

fn (mut io PosixDeviceIO) is_writable(fd int) (bool, DeviceError) {
	mut info := C.stat{}
	if C.fstat(fd, &info) < 0 {
		return false, device_errno(C.errno)
	}
	return u32(info.st_mode) & u32(0o222) != 0, DeviceError.none
}

// How many entries a listing looks at before it gives up on a directory.
const device_list_entries = 64

// Only the names: what each entry is, its own files say. Entries a
// DeviceNames does not keep are skipped, and the listing stops when it is
// full.
fn (mut io PosixDeviceIO) list(path string, mut names DeviceNames) DeviceError {
	names.count = 0
	dir := C.opendir(&char(path.str))
	if dir == unsafe { nil } {
		return device_errno(C.errno)
	}
	mut name := [device_name_capacity]u8{}
	for _ in 0 .. device_list_entries {
		if names.count >= device_names_capacity {
			break
		}
		entry := C.readdir(dir)
		if entry == unsafe { nil } {
			break
		}
		mut length := 0
		for length < device_name_capacity && entry.d_name[length] != 0 {
			name[length] = u8(entry.d_name[length])
			length++
		}
		// A name that fills the buffer was cut short, so it is not kept.
		if length < device_name_capacity {
			names.add(unsafe { (&name[0]).vbytes(length) })
		}
	}
	C.closedir(dir)
	return .none
}
