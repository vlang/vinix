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

fn test_failure_export_counts_only_admitted_exits_in_an_inclusive_window() ! {
	window := export_uptime(['--uptime-to-ms', '52', '--uptime-from-ms', '51'], failure_export_usage)!
	base := processexits.Record{pid: 1901, accounting_id: 42, at_ns: 51_000_000,
		cpu_ns: 117, peak_rss_bytes: 8192}
	mut counts := FailureCounts{}
	for record in [base, processexits.Record{...base, status: 0x80 | 11},
		processexits.Record{...base, status: 9}, processexits.Record{...base, status: 11},
		processexits.Record{...base, at_ns: 52_999_999, status: 193 << 8},
		processexits.Record{...base, at_ns: 50_999_999, status: 7 << 8},
		processexits.Record{...base, at_ns: 53_000_000, status: 9},
		processexits.Record{...base, accounting_id: 0, status: 9},
		processexits.Record{...base, status: 0x137f}] {
		counts.add(record, window)
	}
	assert json2.encode(counts.summary()) == '{"version":1,"nonzero_exits":1,"signal_deaths":[{"signal":9,"count":1},{"signal":11,"count":2}]}'
	assert json2.encode(FailureCounts{}.summary()) == '{"version":1,"nonzero_exits":0,"signal_deaths":[]}'
}

fn test_failure_export_rejects_invalid_or_conflicting_options() {
	for args in [['--system'], ['--boot-id', '083e2f65-a4cf-4868-93a2-0205ea490815'],
		['--uptime-from-ms'], ['--uptime-to-ms', '9223372036854775808'], ['--uptime-from-ms', '-1'],
		['--uptime-from-ms', '16', '--uptime-to-ms', '15'],
		['--uptime-to-ms', '11', '--uptime-to-ms', '12'],
		['--uptime-from-ms', '1', '--uptime-from-ms', '2']] {
		if _ := export_uptime(args, failure_export_usage) {
			assert false, 'admitted ${args}'
		}
	}
}
