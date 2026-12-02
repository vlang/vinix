// SPDX-License-Identifier: GPL-2.0-or-later
// Copyright (c) 2026 Alexander Medvednikov
//
// vinix-security-events: keeps what the kernel decided. It reads
// /proc/security_events four times a second and appends what is new to
// /var/log/vinix-audit/events.log, synced to the disk before it considers a
// record kept. Gaps -- records the kernel overwrote before they were read --
// are written down as gaps, with their exact numbers.
//
// The log is set aside and a new one begun when it passes a size, and
// set-aside logs are deleted by count and by age: /etc/vinix/audit.conf,
// eventcore/core.v. Nothing else ever deletes a record.
//
//	vinix-security-events            run until stopped
//	vinix-security-events --once     one pass, for a test or a shutdown
//	vinix-security-events --status   show the kernel and log watermarks
//	vinix-security-events --status-json   show collector state and watermarks as JSON
//	vinix-security-events --flush    collect once and print the watermarks
//
// --source FILE, --directory DIR and --settings FILE name other places, for
// tests; --interval-ms N another pace.
//
// It must be root: the kernel shows the stream to nobody else, and the log
// is nobody else's to read. A directory or a log that is a link, is not
// root's, or that others can write is refused rather than written into.
module main

import eventcore
import json2
import os
import time

#include <fcntl.h>
#include <errno.h>
#include <unistd.h>
#include <sys/file.h>
#include <sys/stat.h>

fn C.fsync(fd int) int
fn C.pread(fd int, buffer voidptr, count uint, offset i64) int
fn C.fstat(fd int, buf &C.stat) int
fn C.fchmod(fd int, mode u32) int
fn C.ftruncate(int, u64) int
fn C.flock(fd int, operation int) int
fn C.fcntl(int, int, ...int) int
fn C.openat(int, &char, int, ...int) int
fn C.execv(&char, &&char) int
fn C.usleep(microseconds u32) int
fn C.geteuid() u32

const kernel_source = '/proc/security_events'
const log_directory = '/var/log/vinix-audit'
const settings_path = '/etc/vinix/audit.conf'
const collection_rounds = 32
const collector_lock_file = '.collector.lock'
const collector_lock_env = 'VINIX_SECURITY_EVENTS_LOCK_FD'

struct Collector {
	source    string
	directory string
	retention eventcore.Retention
}

struct CollectionStatus {
	version            int = 1
	boot_id            string
	collector_running  bool
	kernel_total       u64
	kernel_retained    u64
	kernel_overwritten u64
	log_through        u64
	pending            u64
}

fn fail(message string) {
	eprintln('vinix-security-events: ${message}')
	exit(1)
}

fn (c &Collector) log_path() string {
	return os.join_path(c.directory, 'events.log')
}

// Proc snapshots have no useful stat size. Read at most one byte beyond
// the format limit so a bad source cannot grow the collector's heap.
fn read_bounded(path string, limit int) !string {
	fd := C.open(path.str, C.O_RDONLY | C.O_NOFOLLOW | C.O_NONBLOCK | C.O_CLOEXEC)
	if fd < 0 { return error('cannot open ${path}') }
	defer { C.close(fd) }
	mut info := C.stat{}
	if C.fstat(fd, &info) != 0 || info.st_mode & 0o170000 != 0o100000 {
		return error('${path} must be a regular file')
	}
	buffer := []u8{len: limit + 1}
	defer { unsafe { buffer.free() } }
	mut used := 0
	for used < buffer.len {
		count := C.read(fd, unsafe { &u8(buffer.data) + used }, uint(buffer.len - used))
		if count < 0 && C.errno == C.EINTR { continue }
		if count < 0 { return error('cannot read ${path}') }
		if count == 0 { return unsafe { tos(buffer.data, used).clone() } }
		used += int(count)
	}
	return error('${path} exceeds ${limit} bytes')
}

// The directory inode is also the lock, covering both log slots during rotation.
fn (c &Collector) lock_directory(writing bool) !int {
	if writing {
		os.mkdir_all(c.directory, mode: 0o700)!
	}
	dir := C.open(c.directory.str, C.O_RDONLY | C.O_DIRECTORY | C.O_NOFOLLOW | C.O_CLOEXEC)
	if dir < 0 {
		if !writing && C.errno == C.ENOENT { return -1 }
		return error('cannot open ${c.directory}')
	}
	mut info := C.stat{}
	if C.fstat(dir, &info) != 0 || info.st_uid != C.geteuid() || info.st_mode & 0o077 != 0 {
		C.close(dir)
		return error("${c.directory} is not root's alone")
	}
	operation := if writing { C.LOCK_EX } else { C.LOCK_SH }
	for C.flock(dir, operation) != 0 {
		if C.errno != C.EINTR {
			C.close(dir)
			return error('cannot lock ${c.directory}')
		}
	}
	if writing && info.st_mode & 0o777 != 0o700 && C.fchmod(dir, 0o700) != 0 {
		C.close(dir)
		return error('cannot protect ${c.directory}')
	}
	return dir
}

fn open_log(dir int, name string, flags int) !(int, i64) {
	fd := C.openat(dir, name.str, flags | C.O_NOFOLLOW | C.O_NONBLOCK | C.O_CLOEXEC, 0o600)
	if fd < 0 {
		if flags & C.O_CREAT == 0 && C.errno == C.ENOENT { return -1, 0 }
		return error('cannot open ${name}')
	}
	mut info := C.stat{}
	if C.fstat(fd, &info) != 0 || u32(info.st_mode) & 0o170077 != 0o100000 || info.st_nlink != 1
		|| info.st_uid != C.geteuid() || info.st_size < 0 {
		C.close(fd)
		return error('${name} must be a private log owned by the collector')
	}
	return fd, info.st_size
}

fn try_collector_lock(fd int, operation int) !bool {
	for C.flock(fd, operation | C.LOCK_NB) != 0 {
		if C.errno == C.EINTR { continue }
		if C.errno == C.EWOULDBLOCK { return false }
		return error('cannot check the continuous collector lock')
	}
	return true
}

fn same_open_file(inherited int, opened int) bool {
	mut left := C.stat{}
	mut right := C.stat{}
	return C.fstat(inherited, &left) == 0 && C.fstat(opened, &right) == 0
		&& left.st_dev == right.st_dev && left.st_ino == right.st_ino
}

// Continuous collection holds a separate lock even between polls. Only
// its verified open file survives exec, so a stale file never proves liveness.
fn (c &Collector) hold_continuous_lock() !int {
	dir := c.lock_directory(true)!
	defer { C.close(dir) }
	opened, _ := open_log(dir, collector_lock_file, C.O_RDWR | C.O_CREAT)!
	mut held := opened
	raw := os.getenv(collector_lock_env)
	inherited := raw.int()
	if inherited >= 0 && inherited != opened && raw == inherited.str()
		&& same_open_file(inherited, opened) {
		C.close(opened)
		held = inherited
	}
	locked := try_collector_lock(held, C.LOCK_EX) or {
		C.close(held)
		return err
	}
	if !locked {
		C.close(held)
		return error('continuous security event collection is already running')
	}
	if C.fcntl(held, C.F_SETFD, 0) != 0 || os.setenv(collector_lock_env, held.str(), true) != 0 {
		C.close(held)
		return error('cannot retain the continuous collector lock across restart')
	}
	return held
}

fn (c &Collector) continuous_running() !bool {
	dir := c.lock_directory(false)!
	if dir < 0 { return false }
	defer { C.close(dir) }
	fd, _ := open_log(dir, collector_lock_file, C.O_RDONLY)!
	if fd < 0 { return false }
	defer { C.close(fd) }
	// Shared probes can overlap without making other readers report running.
	available := try_collector_lock(fd, C.LOCK_SH)!
	return !available
}

fn read_tail(dir int, name string) !eventcore.Cursor {
	fd, size := open_log(dir, name, C.O_RDONLY)!
	if fd < 0 { return eventcore.Cursor{} }
	defer { C.close(fd) }
	if size == 0 { return eventcore.Cursor{} }
	wanted := int(if size > 65536 { i64(65536) } else { size })
	buffer := []u8{len: wanted}
	defer { unsafe { buffer.free() } }
	if C.pread(fd, buffer.data, uint(wanted), size - wanted) != wanted {
		return error('cannot read the end of ${name}')
	}
	// The first line of a window into the middle of a file is half a line.
	mut start := 0
	if size > wanted {
		for start < wanted && buffer[start] != `\n` { start++ }
		start++
		if start >= wanted { return eventcore.Cursor{} }
	}
	return eventcore.cursor_from_log(unsafe { tos(&u8(buffer.data) + start, wanted - start) })
}

fn read_cursor(dir int) !eventcore.Cursor {
	if dir < 0 { return eventcore.Cursor{} }
	current := read_tail(dir, 'events.log')!
	if current.boot != '' { return current }
	// If the collector stopped between rotating and appending, the previous
	// file still supplies the last completed sequence.
	return read_tail(dir, 'events.log.1')
}

// Set the log aside when it has grown past its size, and delete what the
// settings say is no longer kept.
fn (c &Collector) rotate() {
	path := c.log_path()
	// Only a log this collector would also write to is set aside: anything
	// else under that name stays where open_log() will refuse it.
	info := os.lstat(path) or { os.Stat{} }
	if info.get_filetype() == .regular && i64(info.size) >= c.retention.max_bytes {
		os.rm('${path}.${c.retention.keep_files}') or {}
		for index := c.retention.keep_files - 1; index >= 1; index-- {
			os.rename('${path}.${index}', '${path}.${index + 1}') or {}
		}
		os.rename(path, '${path}.1') or {}
	}
	// Beyond the count: a setting that was lowered.
	for index in c.retention.keep_files + 1 .. 65 {
		os.rm('${path}.${index}') or {}
	}
	if c.retention.max_age_days > 0 {
		oldest := time.now().unix() - i64(c.retention.max_age_days) * 86400
		for index in 1 .. c.retention.keep_files + 1 {
			aside := '${path}.${index}'
			if os.exists(aside) && os.file_last_mod_unix(aside) < oldest {
				os.rm(aside) or {}
			}
		}
	}
}

// One pass with the kernel sample and log watermark taken under the same lock.
fn (c &Collector) sample(write bool) !(eventcore.Snapshot, eventcore.Cursor) {
	dir := c.lock_directory(write)!
	defer { if dir >= 0 { C.close(dir) } }
	cursor := read_cursor(dir)!
	text := read_bounded(c.source, eventcore.max_snapshot)!
	defer { unsafe { text.free() } }
	snapshot := eventcore.parse_snapshot(text) or { return error('${c.source}: ${err.msg()}') }
	if !write { return snapshot, cursor }
	lines, next := eventcore.advance(cursor, snapshot, time.now().unix())
	if lines.len == 0 {
		return snapshot, next
	}
	c.rotate()
	fd, size := open_log(dir, 'events.log', C.O_RDWR | C.O_APPEND | C.O_CREAT)!
	defer { C.close(fd) }
	mut prefix := ''
	if size > 0 {
		mut last := u8(0)
		if C.pread(fd, &last, 1, size - 1) != 1 {
			return error('cannot read the security event log boundary')
		}
		if last != `\n` { prefix = ' [incomplete]\n' }
	}
	data := prefix + lines.join('\n') + '\n'
	mut done := 0
	for done < data.len {
		put := C.write(fd, unsafe { data.str + done }, uint(data.len - done))
		if put < 0 && C.errno == C.EINTR { continue }
		if put <= 0 {
			C.ftruncate(fd, u64(size))
			return error('cannot write ${c.log_path()}')
		}
		done += int(put)
	}
	if C.fsync(fd) != 0 || C.fsync(dir) != 0 {
		C.ftruncate(fd, u64(size))
		return error('cannot sync ${c.log_path()}')
	}
	return snapshot, next
}

fn collection_status(snapshot eventcore.Snapshot, cursor eventcore.Cursor, running bool) CollectionStatus {
	through := if cursor.boot == snapshot.boot && cursor.last <= snapshot.total {
		cursor.last
	} else {
		u64(0)
	}
	return CollectionStatus{
		boot_id: snapshot.boot
		collector_running: running
		kernel_total: snapshot.total
		kernel_retained: snapshot.retained
		kernel_overwritten: snapshot.dropped
		log_through: through
		pending: snapshot.total - through
	}
}

fn print_status(status CollectionStatus) {
	println('vinix-security-events ${status.version}\nboot ${status.boot_id}\nkernel-total ${status.kernel_total}\nkernel-retained ${status.kernel_retained}\nkernel-overwritten ${status.kernel_overwritten}\nlog-through ${status.log_through}\npending ${status.pending}')
}

fn main() {
	mut source := kernel_source
	mut directory := log_directory
	mut settings := settings_path
	mut mode := ''
	mut interval := 250
	mut i := 1
	for i < os.args.len {
		option := os.args[i]
		i++
		if option in ['--once', '--status', '--status-json', '--flush'] {
			if mode != '' { fail('choose one of --once, --status, --status-json or --flush') }
			mode = option
			continue
		}
		if i >= os.args.len {
			fail('${option} needs a value')
		}
		match option {
			'--source' { source = os.args[i] }
			'--directory' { directory = os.args[i] }
			'--settings' { settings = os.args[i] }
			'--interval-ms' { interval = os.args[i].int() }
			else { fail('unknown option ${option}') }
		}
		i++
	}
	if interval < 10 || interval > 60000 {
		fail('--interval-ms must be between 10 and 60000')
	}
	owned := C.geteuid() == 0
	if !owned && (source == kernel_source || directory == log_directory) {
		fail('system audit requires root')
	}
	read_only := mode in ['--status', '--status-json']
	mut retention := eventcore.Retention{}
	if !read_only && (os.exists(settings) || os.is_link(settings)) {
		info := os.lstat(settings) or {
			fail('cannot inspect ${settings}')
			return
		}
		if info.get_filetype() != .regular || info.mode & 0o022 != 0 || (owned && info.uid != 0) {
			fail("${settings} is not root's alone")
		}
		config := read_bounded(settings, 4096) or {
			fail(err.msg())
			return
		}
		defer { unsafe { config.free() } }
		retention = eventcore.parse_retention(config) or {
			fail('${settings}: ${err.msg()}')
			return
		}
	}
	collector := Collector{
		source:    source
		directory: directory
		retention: retention
	}
	if mode != '' {
		snapshot, cursor := collector.sample(!read_only) or {
			fail(err.msg())
			return
		}
		if read_only {
			running := collector.continuous_running() or { fail(err.msg()); return }
			status := collection_status(snapshot, cursor, running)
			if mode == '--status-json' {
				line := json2.encode(status)
				defer { unsafe { line.free() } }
				println(line)
			} else {
				print_status(status)
				println('collector ${if running { 'running' } else { 'stopped' }}')
			}
		} else if mode == '--flush' {
			print_status(collection_status(snapshot, cursor, false))
		}
		return
	}
	held := collector.hold_continuous_lock() or { fail(err.msg()); return }
	defer { C.close(held) }
	for _ in 0 .. collection_rounds {
		_, _ = collector.sample(true) or {
			eprintln('vinix-security-events: ${err.msg()}')
			eventcore.Snapshot{}, eventcore.Cursor{}
		}
		C.usleep(u32(interval) * 1000)
	}
	restart_collection()
}

// The static collector has no garbage collector. An in-place exec bounds
// allocations between restarts, preserves the PID and reopens the saved
// cursor on the next pass. Linux's executable link selects the same
// executable inode even when its installed name has moved.
fn restart_collection() {
	image := $if linux { '/proc/self/exe' } $else { os.executable() }
	if !image.starts_with('/') { fail('cannot resolve the collector executable') }
	mut argv := []&char{cap: os.args.len + 1}
	for arg in os.args { argv << &char(arg.str) }
	argv << &char(unsafe { nil })
	C.execv(image.str, argv.data)
	fail('cannot restart collection: ${os.last_error()}')
}
