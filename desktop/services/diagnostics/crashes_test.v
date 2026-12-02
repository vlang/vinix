// SPDX-License-Identifier: GPL-2.0-or-later
module main

import json2

fn test_retained_crash_abi_and_metadata() ! {
	assert sizeof(CrashRecord) == 160
	record := CrashRecord{
		pid: 23
		signal: 11
		accounting_id: 9007199254740993
		at_ns: 9999999
		frame_count: 2
		frames: [u64(0x10), 0x2345, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0]!
	}
	crash := decode_crash(&record)!
	assert crash.pid == 23
	assert crash.signal == 11
	assert crash.accounting_id == '9007199254740993'
	assert crash.uptime_ms == 9
	assert crash.frames == ['0x10', '0x2345']
	policy_record := CrashRecord{
		...record
		signal: 31
	}
	assert decode_crash(&policy_record)!.signal == 31
}

fn test_retained_crash_rejects_invalid_frame_count_and_stale_addresses() {
	for count in [u32(0), 2, task_stack_limit + 1] {
		record := CrashRecord{
			pid: 1
			signal: 11
			accounting_id: 1
			frame_count: count
			frames: [u64(1), 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0]!
		}
		decode_crash(&record) or { continue }
		assert false
	}
	record := CrashRecord{
		pid: 1
		signal: 11
		accounting_id: 1
		frame_count: 1
		frames: [u64(1), 2, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0]!
	}
	decode_crash(&record) or { return }
	assert false
}

fn test_crash_export_counts_only_validated_signals_in_the_inclusive_window() ! {
	base := CrashRecord{
		pid:           5100
		signal:        11
		accounting_id: 9007199254740993
		at_ns:         51_000_000
		frame_count:   1
		frames:        [u64(0xdeadbeef), 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0]!
	}
	mut records := [crash_capacity]CrashRecord{}
	records[0] = base
	records[1] = CrashRecord{...base, signal: 4, at_ns: 51_999_999}
	records[2] = CrashRecord{...base, at_ns: 51_500_000}
	records[3] = CrashRecord{...base, signal: 31, at_ns: 50_999_999}
	records[4] = CrashRecord{...base, signal: 7, at_ns: 52_000_000}
	table := CrashTable{count: 5, records: records}
	window := export_uptime(['--uptime-from-ms', '51', '--uptime-to-ms', '51'], crash_export_usage)!
	assert json2.encode(table.summarize(window)!) == '{"version":1,"signals":[{"signal":4,"count":1},{"signal":11,"count":2}]}'
	assert json2.encode(table.summarize(UptimeWindow{from_ms: 53})!) == '{"version":1,"signals":[]}'
	records[4] = CrashRecord{...base, signal: 65}
	invalid := CrashTable{count: 5, records: records}
	if _ := invalid.summarize(window) {
		assert false, 'accepted a corrupt crash snapshot'
	}
}

fn test_crash_export_rejects_scope_overrides_before_opening_the_table() {
	for args in [['--system'], ['--boot-id', '00112233-4455-4677-8899-aabbccddeeff'], ['--uptime-to-ms', '']] {
		summarize_crashes(args) or {
			assert err.msg() == uptime_error || err.msg().starts_with('usage: vinix-diagnostics export-crashes ')
			continue
		}
		assert false, 'accepted unsupported crash export options'
	}
}
