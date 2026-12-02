// SPDX-License-Identifier: GPL-2.0-or-later
module main

import json2

#include <errno.h>
#include <fcntl.h>
#include <unistd.h>

const crash_capacity = 256
const crash_header_bytes = 16
const crash_export_usage = 'export-crashes${uptime_options}'

// Version 1 of /dev/process-crashes.
struct CrashRecord {
	pid           i32
	signal        i32
	accounting_id u64
	at_ns         u64
	frame_count   u32
	reserved      u32
	frames        [task_stack_limit]u64
}

struct CrashTable {
	version     u32
	record_size u32
	count       u32
	reserved    u32
	records     [crash_capacity]CrashRecord
}

struct Crash {
	pid           i32
	signal        i32
	accounting_id string
	uptime_ms     u64
	frames        []string
}

struct CrashReport {
	version int = 1
	crashes []Crash
}

struct CrashSummary {
	version int = 1
	signals []SignalCount
}

fn validate_crash(record &CrashRecord) ! {
	if record.pid <= 0 || record.accounting_id == 0 || record.signal !in [4, 5, 7, 8, 11, 31]!
		|| record.frame_count == 0 || record.frame_count > task_stack_limit || record.reserved != 0 {
		return error('invalid retained user crash record')
	}
	// A short walk zero-pads the rest of the fixed ABI record.
	for index, address in record.frames {
		if (index < int(record.frame_count)) != (address != 0) {
			return error('invalid retained user crash address list')
		}
	}
}

fn decode_crash(record &CrashRecord) !Crash {
	validate_crash(record)!
	mut frames := []string{cap: int(record.frame_count)}
	for index in 0 .. int(record.frame_count) {
		frames << '0x${record.frames[index]:x}'
	}
	return Crash{
		pid: record.pid
		signal: record.signal
		accounting_id: record.accounting_id.str()
		uptime_ms: record.at_ns / 1_000_000
		frames: frames
	}
}

fn read_crash_table(mut table CrashTable) ! {
	fd := C.open(c'/dev/process-crashes', C.O_RDONLY | C.O_CLOEXEC | C.O_NOFOLLOW | C.O_NONBLOCK, 0)
	if fd < 0 { return error('cannot open the retained user crash table') }
	defer { C.close(fd) }
	mut bytes := i64(0)
	for {
		bytes = i64(C.read(fd, unsafe { &table }, u32(sizeof(CrashTable))))
		if bytes >= 0 || C.errno != C.EINTR { break }
	}
	if bytes < crash_header_bytes || table.version != 1 || table.record_size != u32(sizeof(CrashRecord))
		|| table.count > crash_capacity || table.reserved != 0
		|| bytes != crash_header_bytes + i64(table.count) * i64(sizeof(CrashRecord)) {
		return error('cannot read the retained user crash table')
	}
}

fn crash_report() !string {
	mut table := &CrashTable{}
	defer { release_task_bytes(unsafe { &u8(table) }, uint(sizeof(CrashTable))) }
	read_crash_table(mut table)!
	mut crashes := []Crash{cap: int(table.count)}
	defer {
		for crash in crashes {
			for frame in crash.frames { clear_task_bytes(frame.str, uint(frame.len)) }
			unsafe {
				crash.frames.free()
				crash.accounting_id.free()
			}
		}
		unsafe { crashes.free() }
	}
	for index in 0 .. int(table.count) { crashes << decode_crash(unsafe { &table.records[index] })! }
	return json2.encode(CrashReport{ crashes: crashes })
}

fn (table &CrashTable) summarize(window UptimeWindow) !CrashSummary {
	mut counts := [max_task_signal + 1]int{}
	for index in 0 .. int(table.count) {
		record := unsafe { &table.records[index] }
		validate_crash(record)!
		if window.includes(record.at_ns) {
			counts[record.signal]++
		}
	}
	return CrashSummary{signals: signal_counts(counts)}
}

fn summarize_crashes(args []string) !CrashSummary {
	window := export_uptime(args, crash_export_usage)!
	mut table := &CrashTable{}
	defer { release_task_bytes(unsafe { &u8(table) }, uint(sizeof(CrashTable))) }
	read_crash_table(mut table)!
	return table.summarize(window)
}
