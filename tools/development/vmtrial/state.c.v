// SPDX-License-Identifier: GPL-2.0-or-later
module vmtrial

import desktop.diagnosticlog
import json2
import os
import time
import tools.accounts.trialboot

#include <errno.h>
#include <fcntl.h>
#include <sys/file.h>
#include <sys/stat.h>
#include <time.h>
#include <unistd.h>

fn C.clock_gettime(int, &C.timespec) int
fn C.open(&char, int, ...int) int
fn C.openat(int, &char, int, ...int) int
fn C.close(int) int
fn C.fstat(int, &C.stat) int
fn C.fstatat(int, &char, &C.stat, int) int
fn C.geteuid() int
fn C.flock(int, int) int
fn C.fchmod(int, u32) int
fn C.read(int, voidptr, uint) int
fn C.write(int, voidptr, uint) int
fn C.renameat(int, &char, int, &char) int
fn C.unlinkat(int, &char, int) int

const ticket_name = 'slot-trial.json'
const pending_name = '.slot-trial.pending'
const record_limit = 1024

struct Identity {
	device u64
	inode  u64
}

pub struct Ticket {
	parent Identity @[skip]
	file   Identity @[skip]
pub:
	format           int = 1 @[required]
	challenge        string  @[required]
	current_esp      string  @[required]
	candidate_esp    string  @[required]
	previous_boot_id string  @[required]
	deadline_ns      u64     @[required]
}

struct Confirmation {
	format       int = 1 @[required]
	challenge    string  @[required]
	boot_id      string  @[required]
	confirmed_ns u64     @[required]
}

struct State {
	path     string
	fd       int
	identity Identity
}

// VM owners and verifiers must share the host clock epoch. On Darwin, V's
// process-local monotonic clock instead starts when each executable starts.
pub fn now() u64 {
	mut stamp := C.timespec{}
	if C.clock_gettime(C.CLOCK_MONOTONIC, &stamp) != 0 {
		panic('cannot read the host monotonic clock')
	}
	return u64(stamp.tv_sec) * u64(time.second) + u64(stamp.tv_nsec)
}

pub fn is_busy(err IError) bool {
	return err.code() == C.EWOULDBLOCK
}

fn identity(stat C.stat) Identity {
	return Identity{u64(stat.st_dev), u64(stat.st_ino)}
}

fn private_directory(stat C.stat) bool {
	return stat.st_uid == u32(C.geteuid()) && stat.st_mode & 0o177777 == 0o040700
}

fn private_file(stat C.stat) bool {
	return stat.st_uid == u32(C.geteuid()) && stat.st_mode & 0o177777 == 0o100600
		&& stat.st_nlink == 1
}

fn open_state(path string, mode int) !State {
	if path == '' || path.contains('\x00') { return error('expected a private VM state directory') }
	absolute := os.abs_path(path)
	fd := C.open(absolute.str, C.O_RDONLY | C.O_DIRECTORY | C.O_NOFOLLOW | C.O_CLOEXEC)
	if fd < 0 { return error('cannot open VM trial state: ${os.last_error()}') }
	mut opened := false
	defer { if !opened { C.close(fd) } }
	mut info := C.stat{}
	if C.fstat(fd, &info) != 0 || !private_directory(info) {
		return error('VM trial state must be mode 0700 and owned by the caller')
	}
	lock_deadline := now() + u64(250 * time.millisecond)
	for C.flock(fd, mode | C.LOCK_NB) != 0 {
		if C.errno != C.EINTR && C.errno != C.EWOULDBLOCK {
			return error('cannot lock VM trial state: ${os.last_error()}')
		}
		if now() >= lock_deadline {
			return error_with_code('VM trial state is busy', C.EWOULDBLOCK)
		}
		time.sleep(2 * time.millisecond)
	}
	state := State{absolute, fd, identity(info)}
	state.check()!
	opened = true
	return state
}

fn (state State) check() ! {
	mut named := C.stat{}
	if C.fstatat(C.AT_FDCWD, state.path.str, &named, C.AT_SYMLINK_NOFOLLOW) != 0
		|| !private_directory(named) || identity(named) != state.identity {
		return error('VM trial state directory changed')
	}
}

fn (state State) inspect(name string) !(bool, C.stat) {
	mut info := C.stat{}
	if C.fstatat(state.fd, name.str, &info, C.AT_SYMLINK_NOFOLLOW) != 0 {
		if C.errno == C.ENOENT { return false, info }
		return os.error_posix()
	}
	if !private_file(info) {
		return error('${name} must be a private regular file owned by the caller')
	}
	return true, info
}

fn (state State) read_bytes(name string) !(string, Identity) {
	fd := C.openat(state.fd, name.str, C.O_RDONLY | C.O_NOFOLLOW | C.O_NONBLOCK | C.O_CLOEXEC)
	if fd < 0 { return os.error_posix() }
	defer { C.close(fd) }
	mut info := C.stat{}
	if C.fstat(fd, &info) != 0 || !private_file(info) || info.st_size <= 0 || info.st_size > record_limit {
		return error('expected a bounded private VM trial record: ${name}')
	}
	mut data := [record_limit + 1]u8{}
	mut length := 0
	for length <= int(info.st_size) {
		count := C.read(fd, unsafe { &data[0] + length }, u32(int(info.st_size) + 1 - length))
		if count < 0 && C.errno == C.EINTR { continue }
		if count < 0 { return os.error_posix() }
		if count == 0 { break }
		length += count
	}
	found, named := state.inspect(name)!
	if length != int(info.st_size) || !found || identity(named) != identity(info)
		|| named.st_size != info.st_size {
		return error('VM trial record changed while reading: ${name}')
	}
	state.check()!
	return unsafe { tos(&data[0], length).clone() }, identity(info)
}

fn (state State) remove(name string) ! {
	found, _ := state.inspect(name)!
	if found && C.unlinkat(state.fd, name.str, 0) != 0 { return os.error_posix() }
}

fn (state State) write(name string, text string, deadline u64) ! {
	if text.len == 0 || text.len > record_limit { return error('invalid VM trial record length') }
	state.check()!
	state.remove(pending_name)!
	fd := C.openat(state.fd, pending_name.str, C.O_WRONLY | C.O_CREAT | C.O_EXCL | C.O_NOFOLLOW | C.O_CLOEXEC,
		0o600)
	if fd < 0 { return os.error_posix() }
	mut published := false
	mut opened := C.stat{}
	defer {
		if !published {
			mut named := C.stat{}
			if C.fstatat(state.fd, pending_name.str, &named, C.AT_SYMLINK_NOFOLLOW) == 0
				&& identity(opened) == identity(named) {
				C.unlinkat(state.fd, pending_name.str, 0)
			}
		}
		C.close(fd)
	}
	if C.fstat(fd, &opened) != 0 || C.fchmod(fd, 0o600) != 0 { return os.error_posix() }
	mut offset := 0
	for offset < text.len {
		n := C.write(fd, unsafe { text.str + offset }, u32(text.len - offset))
		if n < 0 && C.errno == C.EINTR { continue }
		if n <= 0 { return error('cannot write VM trial record') }
		offset += n
	}
	found, named := state.inspect(pending_name)!
	if !found || identity(named) != identity(opened) || named.st_size != text.len {
		return error('pending VM trial record changed before publication')
	}
	state.check()!
	require_live(deadline)!
	if C.renameat(state.fd, pending_name.str, state.fd, name.str) != 0 { return os.error_posix() }
	published = true
}

fn validate(ticket Ticket) ! {
	if ticket.format != 1 || !diagnosticlog.valid_health_challenge(ticket.challenge)
		|| !trialboot.valid_guid(ticket.current_esp) || !trialboot.valid_guid(ticket.candidate_esp)
		|| ticket.current_esp == ticket.candidate_esp
		|| !diagnosticlog.valid_boot_id(ticket.previous_boot_id) || ticket.deadline_ns == 0 {
		return error('invalid managed VM trial ticket')
	}
}

fn require_live(deadline u64) ! {
	if now() >= deadline { return error('managed VM trial deadline expired') }
}

fn confirmation_name(ticket Ticket) string {
	return 'slot-trial-${ticket.challenge}.confirmed.json'
}

fn (state State) current() !Ticket {
	text, file := state.read_bytes(ticket_name) or {
		if err.code() == C.ENOENT { return error('no active managed VM trial') }
		return err
	}
	ticket := json2.decode[Ticket](text, strict: true) or { return error('invalid managed VM trial ticket') }
	validate(ticket)!
	return Ticket{ ...ticket, parent: state.identity, file: file }
}

fn (state State) require_current(ticket Ticket) ! {
	validate(ticket)!
	active := state.current()!
	// Callers holding the VM lease have the original fields. An observer
	// obtains the ticket through read(), which also remembers both inodes.
	if Ticket{ ...active, parent: ticket.parent, file: ticket.file } != ticket
		|| ticket.parent != Identity{} && ticket.parent != active.parent
		|| ticket.file != Identity{} && ticket.file != active.file {
		return error('managed VM trial ticket changed')
	}
}

// Only the VM controller may replace a ticket, under its VM run lease.
pub fn publish(path string, ticket Ticket) ! {
	validate(ticket)!
	require_live(ticket.deadline_ns)!
	state := open_state(path, C.LOCK_EX)!
	defer { C.close(state.fd) }
	found, _ := state.inspect(ticket_name)!
	used, _ := state.inspect(confirmation_name(ticket))!
	if used { return error('managed VM trial challenge was already used') }
	if found {
		previous := state.current()!
		if previous.challenge == ticket.challenge {
			return error('managed VM trial challenge was already used')
		}
		state.remove(confirmation_name(previous))!
	}
	state.write(ticket_name, json2.encode(ticket) + '\n', ticket.deadline_ns)!
}

pub fn read(path string) !Ticket {
	state := open_state(path, C.LOCK_SH)!
	defer { C.close(state.fd) }
	ticket := state.current()!
	require_live(ticket.deadline_ns)!
	return ticket
}

// A timely confirmation remains observable even if the controller's next
// poll runs after the deadline. An absent record leaves the decision pending.
pub fn accepted(path string, ticket Ticket) !bool {
	state := open_state(path, C.LOCK_SH)!
	defer { C.close(state.fd) }
	state.require_current(ticket)!
	name := confirmation_name(ticket)
	found, _ := state.inspect(name)!
	if !found { return false }
	text, _ := state.read_bytes(name)!
	record := json2.decode[Confirmation](text, strict: true) or { return error('invalid VM trial confirmation') }
	if record.format != 1 || record.challenge != ticket.challenge
		|| !diagnosticlog.valid_boot_id(record.boot_id) || record.boot_id == ticket.previous_boot_id
		|| record.confirmed_ns == 0 || record.confirmed_ns >= ticket.deadline_ns
		|| record.confirmed_ns > now() {
		return error('invalid VM trial confirmation')
	}
	return true
}

pub fn close(path string, ticket Ticket) ! {
	state := open_state(path, C.LOCK_EX)!
	defer { C.close(state.fd) }
	found, _ := state.inspect(ticket_name)!
	if !found { return }
	state.require_current(ticket)!
	state.remove(confirmation_name(ticket))!
	state.remove(pending_name)!
	state.remove(ticket_name)!
}

// A verifier confirms only the exact ticket read before it inspected the
// guest. The controller can retire or replace a ticket during observation.
pub fn confirm(path string, ticket Ticket, boot_id string) ! {
	if ticket.parent == Identity{} || ticket.file == Identity{} {
		return error('read the active managed VM trial before confirming')
	}
	if !diagnosticlog.valid_boot_id(boot_id) || boot_id == ticket.previous_boot_id {
		return error('managed VM trial confirmation requires a fresh boot UUID')
	}
	state := open_state(path, C.LOCK_EX)!
	defer { C.close(state.fd) }
	state.require_current(ticket)!
	require_live(ticket.deadline_ns)!
	name := confirmation_name(ticket)
	found, _ := state.inspect(name)!
	if found { return error('managed VM trial is already confirmed') }
	record := Confirmation{
		format:       1
		challenge:    ticket.challenge
		boot_id:      boot_id
		confirmed_ns: now()
	}
	state.write(name, json2.encode(record) + '\n', ticket.deadline_ns)!
	require_live(ticket.deadline_ns) or {
		state.remove(name)!
		return err
	}
}
