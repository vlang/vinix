// SPDX-License-Identifier: GPL-2.0-or-later
module main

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
