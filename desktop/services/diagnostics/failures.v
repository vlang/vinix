// SPDX-License-Identifier: GPL-2.0-or-later
module main

import desktop.processexits

struct Failure {
	pid           i32
	accounting_id string
	uptime_ms     u64
	signal        ?int
	exit_code     ?int
}

struct FailureReport {
	version  int = 1
	failures []Failure
}

fn failure_from_exit(record processexits.Record) ?Failure {
	if record.pid <= 0 || record.accounting_id == 0 || record.status <= 0 || record.status > 0xffff {
		return none
	}
	// Retained records use wait status encoding. Strip the core flag from
	// signal deaths and omit normal, stopped or otherwise invalid statuses.
	signal := int(record.status & 0x7f)
	code := int(record.status >> 8)
	if signal > 64 || (signal != 0 && code != 0) || (signal == 0 && record.status & 0x80 != 0) {
		return none
	}
	return Failure{
		pid:           record.pid
		accounting_id: record.accounting_id.str()
		uptime_ms:     record.at_ns / 1_000_000
		signal:        if signal != 0 { ?int(signal) } else { none }
		exit_code:     if signal == 0 { ?int(code) } else { none }
	}
}

fn recent_failures() !FailureReport {
	mut table := processexits.Table{}
	if !table.read() { return error('cannot read the retained process exit table') }
	mut failures := []Failure{}
	for index in 0 .. table.len() {
		if failure := failure_from_exit(table.at(index)) { failures << failure }
	}
	return FailureReport{ failures: failures }
}
