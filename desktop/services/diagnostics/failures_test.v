// SPDX-License-Identifier: GPL-2.0-or-later
module main

import desktop.processexits
import json2

fn test_failure_report_decodes_wait_status_and_limits_fields() {
	base := processexits.Record{ pid: 17, accounting_id: 42, at_ns: 51_000_000 }
	failed := failure_from_exit(processexits.Record{ ...base, status: 7 << 8 }) or { panic('lost exit') }
	signaled := failure_from_exit(processexits.Record{ ...base, status: 0x80 | 11 }) or { panic('lost signal') }
	assert failed.exit_code == ?int(7) && failed.signal == none
	assert signaled.signal == ?int(11) && signaled.exit_code == none
	assert failed.pid == 17 && failed.accounting_id == '42' && failed.uptime_ms == 51
	encoded := json2.encode(FailureReport{ failures: [failed, signaled] })
	assert encoded.contains('"exit_code":7') && encoded.contains('"signal":11')
	assert !encoded.contains('cpu_ns') && !encoded.contains('peak_rss_bytes') && !encoded.contains('status')
	for invalid in [0, -1, 0x80, 0x137f, 0xffff, 0x10000, 0x109] {
		assert failure_from_exit(processexits.Record{ ...base, status: invalid }) == none
	}
	assert failure_from_exit(processexits.Record{ ...base, pid: 0, status: 256 }) == none
	assert failure_from_exit(processexits.Record{ ...base, accounting_id: 0, status: 256 }) == none
}
