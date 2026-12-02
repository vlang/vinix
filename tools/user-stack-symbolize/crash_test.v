// SPDX-License-Identifier: GPL-2.0-or-later
module main

import json2

fn test_crash_selection_uses_the_accounting_id_when_pids_are_reused() ! {
	first := CrashRecord{7, 11, '9007199254740993', 100, ['0x1234']}
	second := CrashRecord{7, 5, '9007199254740994', 101, ['0x1235']}
	data := json2.encode(RetainedCrashes{1, [first, second]})
	assert select_crash(data, first.accounting_id)! == first
	assert select_crash(data, second.accounting_id)! == second
	select_crash(data, '7') or {
		assert err.msg() == 'no retained crash with accounting ID 7'
		return
	}
	assert false, 'accepted a PID in place of an accounting ID'
}

fn test_crash_rejects_invalid_records_and_duplicate_ids() {
	record := '{"pid":7,"signal":11,"accounting_id":"8","uptime_ms":0,"frames":["0x1234"]}'
	for records in [
		'[${record},${record}]',
		'[${record.replace('"signal":11', '"signal":9')}]',
		'[${record.replace('"8"', '"18446744073709551616"')}]',
		'[${record.replace('"8"', '"08"')}]',
		'[${record.replace('"0x1234"', '"0x0"')}]',
		'[${record.replace('"0x1234"', '')}]',
		'[${record.replace('"uptime_ms":0,', '')}]',
		'[${record.replace('"uptime_ms":0', '"uptime_ms":-1')}]',
	] {
		select_crash('{"version":1,"crashes":${records}}', '8') or { continue }
		assert false, 'accepted invalid retained crash report ${records}'
	}
	for id in ['0', '01', '+1', '-1', '1.0', '1_0', '18446744073709551616'] {
		validate_accounting_id(id) or { continue }
		assert false, 'accepted invalid accounting ID ${id}'
	}
}

fn test_crash_report_accepts_a_full_ring() ! {
	mut records := []CrashRecord{cap: crash_record_limit}
	for index in 0 .. crash_record_limit - 1 {
		records << CrashRecord{2147483647, 31, (u64(9007199254740993) + u64(index)).str(),
			~u64(0), ['0xffffffffffffffff'].repeat(stack_limit)}
	}
	last := CrashRecord{2147483647, 31, '18446744073709551615', ~u64(0), ['0xffffffffffffffff'].repeat(stack_limit)}
	records << last
	data := json2.encode(RetainedCrashes{1, records})
	assert data.len < crash_report_limit
	assert select_crash(data, last.accounting_id)! == last
	records << last
	select_crash(json2.encode(RetainedCrashes{1, records}), last.accounting_id) or {
		assert err.msg() == 'invalid version 1 retained crash report'
		return
	}
	assert false, 'accepted an oversized crash ring'
}
