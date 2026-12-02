// SPDX-License-Identifier: GPL-2.0-or-later
module main

import json2
import strconv

const crash_record_limit = 256
const crash_report_limit = 128 * 1024

struct CrashRecord {
	pid           int      @[required]
	signal        int      @[required]
	accounting_id string   @[required]
	uptime_ms     u64      @[required]
	frames        []string @[required]
}

struct RetainedCrashes {
	version int           @[required]
	crashes []CrashRecord @[required]
}

struct ResolvedCrash {
	version        int = 1
	pid            int
	signal         int
	accounting_id  string
	uptime_ms      u64
	crashes_sha256 string
	maps_sha256    string
	frames         []Frame
}

fn validate_accounting_id(text string) ! {
	value := strconv.parse_uint(text, 10, 64) or { u64(0) }
	if value == 0 || value.str() != text {
		return error('accounting ID must be a positive decimal 64-bit integer')
	}
}

fn select_crash(data string, accounting_id string) !CrashRecord {
	validate_accounting_id(accounting_id)!
	report := json2.decode[RetainedCrashes](data, strict: true) or {
		return error('invalid retained crash JSON')
	}
	if report.version != 1 || report.crashes.len > crash_record_limit {
		return error('invalid version 1 retained crash report')
	}
	mut selected := -1
	for index, record in report.crashes {
		if record.pid <= 0 || record.signal !in [4, 5, 7, 8, 11, 31]
			|| record.frames.len == 0 || record.frames.len > stack_limit {
			return error('invalid retained crash record')
		}
		validate_accounting_id(record.accounting_id)!
		for frame in record.frames { frame_address(frame)! }
		if record.accounting_id == accounting_id {
			if selected >= 0 { return error('duplicate retained crash accounting ID ${accounting_id}') }
			selected = index
		}
	}
	if selected < 0 { return error('no retained crash with accounting ID ${accounting_id}') }
	return report.crashes[selected]
}

fn symbolize_crash(args []string, source_lines bool, accounting_id string) !ResolvedCrash {
	data := pinned_bytes(args[0], args[1], crash_report_limit, 'crashes')!
	crash := select_crash(data.bytestr(), accounting_id)!
	return ResolvedCrash{
		pid:            crash.pid
		signal:         crash.signal
		accounting_id:  crash.accounting_id
		uptime_ms:      crash.uptime_ms
		crashes_sha256: args[1]
		maps_sha256:    args[3]
		frames:         symbolize_frames(args[2..], crash.frames, source_lines)!
	}
}
