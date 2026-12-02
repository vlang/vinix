// SPDX-License-Identifier: GPL-2.0-or-later
module diagnosticlog

import json2

#include <errno.h>
#include <fcntl.h>
#include <stdio.h>
#include <sys/file.h>
#include <sys/stat.h>
#include <unistd.h>

fn C.openat(int, &char, int, ...int) int
fn C.mkdirat(int, &char, u32) int
fn C.renameat(int, &char, int, &char) int
fn C.fstat(int, &C.stat) int
fn C.flock(int, int) int
fn C.fsync(int) int
fn C.pread(int, voidptr, uint, i64) int
fn C.ftruncate(int, u64) int

const journal_limit = 256 * 1024
const record_limit = 512
const active_file = 'events.jsonl'
const previous_file = 'events.previous.jsonl'
const journal_busy_code = int(C.EWOULDBLOCK)
pub const max_tail_records = 256

pub struct Journal {
	parent    string
	directory string
	uid       u32
}

pub fn system() !Journal {
	if C.getuid() != 0 || C.geteuid() != 0 {
		return error('system diagnostics require root')
	}
	return Journal{'/var/log', 'vinix-diagnostics', 0}
}

pub fn session(home string) !Journal {
	uid := u32(C.getuid())
	if uid != u32(C.geteuid()) || !home.starts_with('/') || home == '/' || home.contains('\x00') {
		return error('a private local session home is required')
	}
	return Journal{home, '.vinix-diagnostics', uid}
}

fn (j Journal) open_directory(create bool) !int {
	if j.directory == '' {
		return error('diagnostics scope is unset')
	}
	flags := C.O_DIRECTORY | C.O_NOFOLLOW | C.O_CLOEXEC | C.O_RDONLY
	parent := C.open(&char(j.parent.str), flags, 0)
	if parent < 0 {
		return error('cannot open diagnostics parent directory')
	}
	defer { C.close(parent) }
	mut info := C.stat{}
	if C.fstat(parent, unsafe { &info }) != 0 || u32(info.st_uid) != j.uid || u32(info.st_mode) & 0o022 != 0 {
		return error('diagnostics parent directory has unsafe ownership or permissions')
	}
	if create {
		if C.mkdirat(parent, &char(j.directory.str), 0o700) == 0 {
			if C.fsync(parent) != 0 {
				return error('cannot sync the diagnostics parent directory')
			}
		} else if C.errno != C.EEXIST {
			return error('cannot create the diagnostics directory')
		}
	}
	fd := C.openat(parent, &char(j.directory.str), flags)
	if fd < 0 {
		if !create && C.errno == C.ENOENT {
			return -1
		}
		return error('cannot open the diagnostics directory')
	}
	if C.fstat(fd, unsafe { &info }) != 0 || u32(info.st_uid) != j.uid || u32(info.st_mode) & 0o777 != 0o700 {
		C.close(fd)
		return error('diagnostics directory must be private to its owner')
	}
	return fd
}

struct File {
	fd   int = -1
	size i64
	dev  u64
	ino  u64
}

fn (f File) close() {
	if f.fd >= 0 {
		C.close(f.fd)
	}
}

fn (j Journal) open_file(dir int, name string, flags int) !File {
	fd := C.openat(dir, &char(name.str), flags | C.O_NOFOLLOW | C.O_NONBLOCK | C.O_CLOEXEC, 0o600)
	if fd < 0 {
		if flags & C.O_CREAT == 0 && C.errno == C.ENOENT {
			return File{}
		}
		return error('cannot open the diagnostics file')
	}
	mut info := C.stat{}
	if C.fstat(fd, unsafe { &info }) != 0 || u32(info.st_uid) != j.uid || info.st_nlink != 1
		|| u32(info.st_mode) & (u32(C.S_IFMT) | 0o777) != u32(C.S_IFREG) | 0o600
		|| info.st_size < 0 || info.st_size > journal_limit {
		C.close(fd)
		return error('diagnostics file has unsafe ownership, links, permissions or size')
	}
	return File{fd, info.st_size, u64(info.st_dev), u64(info.st_ino)}
}

fn (j Journal) lock(dir int, writing bool) !File {
	flags := if writing { C.O_RDWR | C.O_CREAT } else { C.O_RDONLY }
	held := j.open_file(dir, 'lock', flags)!
	if held.fd >= 0 && C.flock(held.fd, (if writing { C.LOCK_EX } else { C.LOCK_SH }) | C.LOCK_NB) != 0 {
		code := C.errno
		held.close()
		if code == journal_busy_code || code == C.EINTR {
			return error_with_code('diagnostics journal is busy or unavailable', journal_busy_code)
		}
		return error('diagnostics journal is busy or unavailable')
	}
	return held
}

fn (j Journal) open_active(dir int, count int) !File {
	previous := j.open_file(dir, previous_file, C.O_RDONLY)!
	previous.close()
	active := j.open_file(dir, active_file, C.O_RDWR | C.O_CREAT | C.O_APPEND)!
	// Budget both the separator after an interrupted write and the newline.
	if active.size + count + 3 <= journal_limit {
		return active
	}
	active.close()
	if C.renameat(dir, &char(active_file.str), dir, &char(previous_file.str)) != 0 {
		return error('cannot rotate the diagnostics journal')
	}
	return j.open_file(dir, active_file, C.O_RDWR | C.O_CREAT | C.O_EXCL | C.O_APPEND)
}

pub fn (j Journal) append(e Event) ! {
	boot_id := current_boot_id() or {
		unsafe { err.free() }
		''
	}
	defer { unsafe { boot_id.free() } }
	line := json_line(Event{ ...e, boot_id: boot_id })
	if line == '' {
		return error('invalid diagnostics event')
	}
	defer { unsafe { line.free() } }
	if line.len >= record_limit {
		return error('diagnostics record is too large')
	}
	dir := j.open_directory(true)!
	defer { C.close(dir) }
	held := j.lock(dir, true)!
	defer { held.close() }
	active := j.open_active(dir, line.len)!
	defer { active.close() }
	mut buffer := [record_limit + 2]u8{}
	mut start := 0
	if active.size > 0 {
		mut last := u8(0)
		if C.pread(active.fd, &last, 1, active.size - 1) != 1 {
			return error('cannot read the diagnostics boundary')
		}
		if last != `\n` {
			// An interrupted record must stay invalid even if its JSON was
			// complete and only the newline was missing.
			buffer[0] = `!`
			buffer[1] = `\n`
			start = 2
		}
	}
	for i, byte in line {
		buffer[start + i] = byte
	}
	buffer[start + line.len] = `\n`
	count := start + line.len + 1
	if C.write(active.fd, &buffer[0], u32(count)) != count {
		C.ftruncate(active.fd, u64(active.size))
		return error('cannot append the diagnostics event')
	}
	if C.fsync(active.fd) != 0 || C.fsync(dir) != 0 {
		return error('cannot sync the diagnostics journal')
	}
}

// The boot/session supervisor stays operational if journal storage fails.
pub fn (j Journal) report(e Event) {
	j.append(e) or {
		message := 'vinix-diagnostics: ${err.msg()}'
		eprintln(message)
		unsafe {
			message.free()
			err.free()
		}
	}
}

pub fn report_system(e Event) {
	j := system() or {
		unsafe { err.free() }
		return
	}
	j.report(e)
}

// Read the event kind as JSON text because the V enum decoder keeps a
// temporary string per record in manual-free builds.
struct StoredEvent {
	version   int    @[required]
	time_unix i64    @[required]
	uptime_ms i64    @[required]
	kind      string @[raw; required]
	component string @[required]
	pid       int    @[required]
	value     int    @[required]
	boot_id   string
}

fn stored_kind(raw string) ?Kind {
	if raw.starts_with('"') {
		name := json2.decode_standard[string](raw) or {
			unsafe { err.free() }
			return none
		}
		defer { unsafe { name.free() } }
		return kind_named(name)
	} else if raw.len > 0 && (raw[0] == `-` || (raw[0] >= `0` && raw[0] <= `9`)) {
		value := json2.decode_standard[int](raw) or {
			unsafe { err.free() }
			return none
		}
		if value >= 0 && value < kind_count {
			return unsafe { Kind(value) }
		}
	}
	return none
}

fn decode_record(line string, options ScanOptions) ?Event {
	record := json2.decode_standard[StoredEvent](line) or {
		unsafe { err.free() }
		return none
	}
	mut keep := false
	defer {
		unsafe {
			record.kind.free()
			if !keep {
				record.component.free()
				record.boot_id.free()
			}
		}
	}
	if (options.boot_id != '' && record.boot_id != options.boot_id)
		|| (options.component != '' && record.component != options.component) {
		return none
	}
	if from := options.uptime_from_ms {
		if record.uptime_ms < from { return none }
	}
	if to := options.uptime_to_ms {
		if record.uptime_ms > to { return none }
	}
	kind := stored_kind(record.kind)?
	if wanted := options.kind {
		if kind != wanted { return none }
	}
	e := Event{record.version, record.time_unix, record.uptime_ms, kind, record.component,
		record.pid, record.value, record.boot_id}
	if !e.valid() { return none }
	keep = true
	return e
}

fn (e Event) release_decoded() {
	unsafe {
		e.component.free()
		e.boot_id.free()
	}
}

fn read_file_buffer(file File, beginning i64) ![]u8 {
	if beginning > file.size { return error('diagnostics journal was truncated during follow') }
	mut buffer := []u8{len: int(file.size - beginning)}
	mut offset := 0
	for offset < buffer.len {
		read := C.pread(file.fd, unsafe { &buffer[offset] }, u32(buffer.len - offset), beginning + offset)
		if read < 0 && C.errno == C.EINTR {
			continue
		}
		if read <= 0 {
			unsafe { buffer.free() }
			return error('cannot read the diagnostics journal')
		}
		offset += int(read)
	}
	return buffer
}

fn record_from_line(buffer []u8, start int, end int, options ScanOptions) ?Event {
	length := end - start
	if length <= 0 || length >= record_limit || buffer[end - 1] != `}` { return none }
	return decode_record(unsafe { tos(&buffer[start], length) }, options)
}

struct RecordCursor {
	buffer []u8
mut:
	offset int
}

fn (mut records RecordCursor) next(options ScanOptions) ?Event {
	for end := records.offset; end < records.buffer.len; end++ {
		if records.buffer[end] != `\n` { continue }
		start := records.offset
		records.offset = end + 1
		if event := record_from_line(records.buffer, start, end, options) {
			return event
		}
	}
	return none
}

fn read_file(file File, beginning i64, options ScanOptions, visit fn (Event)) !i64 {
	if file.size == beginning { return beginning }
	buffer := read_file_buffer(file, beginning)!
	defer { unsafe { buffer.free() } }
	mut records := RecordCursor{ buffer: buffer }
	for {
		entry := records.next(options) or { break }
		visit(entry)
		entry.release_decoded()
	}
	return beginning + records.offset
}

fn (j Journal) snapshot(dir int) ![2]File {
	held := j.lock(dir, false)!
	defer { held.close() }
	if held.fd < 0 {
		return [File{}, File{}]!
	}
	previous := j.open_file(dir, previous_file, C.O_RDONLY)!
	active := j.open_file(dir, active_file, C.O_RDONLY) or {
		previous.close()
		return err
	}
	return [previous, active]!
}

@[params]
pub struct ScanOptions {
pub:
	boot_id        string
	kind           ?Kind
	component      string
	uptime_from_ms ?i64
	uptime_to_ms   ?i64
}

fn (options ScanOptions) validate() ! {
	if options.boot_id != '' && !valid_boot_id(options.boot_id) {
		return error('invalid diagnostics boot filter')
	}
	if options.uptime_from_ms != none || options.uptime_to_ms != none {
		if options.boot_id == '' { return error('a boot identifier is required for diagnostics uptime bounds') }
		from := options.uptime_from_ms or { i64(0) }
		to := options.uptime_to_ms or { max_i64 }
		if from < 0 || to < from { return error('diagnostics uptime bounds must be nonnegative and in order') }
	}
	if options.component != '' && !valid_component_name(options.component) {
		return error('invalid diagnostics component filter')
	}
	if kind := options.kind {
		if int(kind) < 0 || int(kind) >= kind_count {
			return error('invalid diagnostics event kind')
		}
	}
}

fn (j Journal) files() ![2]File {
	dir := j.open_directory(false)!
	if dir < 0 {
		return [File{}, File{}]!
	}
	defer { C.close(dir) }
	return j.snapshot(dir)
}

pub fn (j Journal) scan(visit fn (Event), options ScanOptions) ! {
	options.validate()!
	files := j.files()!
	defer {
		files[0].close()
		files[1].close()
	}
	for file in files {
		read_file(file, 0, options, visit)!
	}
}

fn release_tail(records []Event) {
	for event in records {
		event.release_decoded()
	}
	unsafe { records.free() }
}

// Return the most recent matching records, newest first, from one snapshot.
fn (j Journal) tail_records(count int, options ScanOptions) ![]Event {
	if count < 1 || count > max_tail_records {
		return error('diagnostics tail count must be 1 to ${max_tail_records}')
	}
	options.validate()!
	files := j.files()!
	defer {
		files[0].close()
		files[1].close()
	}
	mut records := []Event{cap: count}
	for index := files.len - 1; index >= 0 && records.len < count; index-- {
		if files[index].size == 0 { continue }
		buffer := read_file_buffer(files[index], 0) or {
			release_tail(records)
			return err
		}
		defer { unsafe { buffer.free() } }
		// Scan backward, treating the start of the file as a line boundary.
		// Bytes after the last newline are incomplete and do not form a row.
		mut end := buffer.len
		for start := buffer.len - 1; start >= -1 && records.len < count; start-- {
			if start >= 0 && buffer[start] != `\n` { continue }
			if end < buffer.len {
				if event := record_from_line(buffer, start + 1, end, options) {
					records << event
				}
			}
			end = start
		}
	}
	return records
}

// Visit the most recent matching records in retention order. Their
// identifiers are borrowed during the callback.
pub fn (j Journal) tail(count int, visit fn (Event), options ScanOptions) ! {
	records := j.tail_records(count, options)!
	defer { release_tail(records) }
	for index := records.len - 1; index >= 0; index-- {
		visit(records[index])
	}
}

// Export only counts grouped by the fixed event types. Component names,
// exact timestamps, PIDs, exit status and raw application output stay private.
pub fn (j Journal) summary(options ScanOptions) !Summary {
	mut counts := [kind_count]int{}
	j.scan(fn [mut counts] (e Event) {
		counts[int(e.kind)]++
	}, options)!
	return summary_counts(counts)
}

// Use the same count-only schema for a bounded retained selection.
pub fn (j Journal) summary_recent(count int, options ScanOptions) !Summary {
	records := j.tail_records(count, options)!
	defer { release_tail(records) }
	mut counts := [kind_count]int{}
	for event in records {
		counts[int(event.kind)]++
	}
	return summary_counts(counts)
}

fn summary_counts(counts [kind_count]int) Summary {
	mut events := []Count{}
	$for kind in Kind.values {
		if counts[kind.value] > 0 {
			events << Count{kind.value, counts[kind.value]}
		}
	}
	return Summary{ events: events }
}
