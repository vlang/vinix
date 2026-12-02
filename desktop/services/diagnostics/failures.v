// SPDX-License-Identifier: GPL-2.0-or-later
module main

import desktop.processexits

const max_failure_signal = 64
const failure_export_usage = 'export-failures${uptime_options}'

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

struct FailureStatus {
	signal    int
	exit_code int
}

fn failure_status(record processexits.Record) ?FailureStatus {
	if record.pid <= 0 || record.accounting_id == 0 || record.status <= 0 || record.status > 0xffff {
		return none
	}
	// Retained records use wait status encoding. Strip the core flag from
	// signal deaths and omit normal, stopped or otherwise invalid statuses.
	signal := int(record.status & 0x7f)
	code := int(record.status >> 8)
	if signal > max_failure_signal || (signal != 0 && code != 0) || (signal == 0 && record.status & 0x80 != 0) {
		return none
	}
	return FailureStatus{signal, code}
}

fn failure_from_exit(record processexits.Record) ?Failure {
	status := failure_status(record)?
	return Failure{
		pid:           record.pid
		accounting_id: record.accounting_id.str()
		uptime_ms:     record.at_ns / 1_000_000
		signal:        if status.signal != 0 { ?int(status.signal) } else { none }
		exit_code:     if status.signal == 0 { ?int(status.exit_code) } else { none }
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

struct FailureUptime {
	from_ms ?i64
	to_ms   ?i64
}

fn failure_uptime(args []string) !FailureUptime {
	mut from_ms := ?i64(none)
	mut to_ms := ?i64(none)
	for at := 0; at < args.len; at += 2 {
		if at + 1 == args.len {
			return error('usage: vinix-diagnostics ${failure_export_usage}')
		}
		if args[at] == '--uptime-from-ms' && from_ms == none {
			from_ms = uptime_bound(args[at + 1]) or { return error(uptime_error) }
		} else if args[at] == '--uptime-to-ms' && to_ms == none {
			to_ms = uptime_bound(args[at + 1]) or { return error(uptime_error) }
		} else {
			return error('usage: vinix-diagnostics ${failure_export_usage}')
		}
	}
	if (from_ms or { 0 }) > (to_ms or { max_i64 }) {
		return error('diagnostics uptime lower bound exceeds upper bound')
	}
	return FailureUptime{from_ms, to_ms}
}

struct SignalDeaths {
	signal int
	count  int
}

struct FailureSummary {
	version      int = 1
	nonzero_exits int
	signal_deaths []SignalDeaths
}

struct FailureCounts {
mut:
	nonzero_exits int
	signals       [max_failure_signal + 1]int
}

fn (mut counts FailureCounts) add(record processexits.Record, window FailureUptime) {
	uptime := i64(record.at_ns / 1_000_000)
	if uptime < (window.from_ms or { 0 }) || uptime > (window.to_ms or { max_i64 }) { return }
	status := failure_status(record) or { return }
	if status.signal == 0 {
		counts.nonzero_exits++
	} else {
		counts.signals[status.signal]++
	}
}

fn (counts &FailureCounts) summary() FailureSummary {
	mut deaths := []SignalDeaths{}
	for signal, count in counts.signals {
		if count != 0 { deaths << SignalDeaths{signal, count} }
	}
	return FailureSummary{nonzero_exits: counts.nonzero_exits, signal_deaths: deaths}
}

fn summarize_failures(args []string) !FailureSummary {
	window := failure_uptime(args)!
	mut table := processexits.Table{}
	if !table.read() { return error('cannot read the retained process exit table') }
	mut counts := FailureCounts{}
	for index in 0 .. table.len() { counts.add(table.at(index), window) }
	return counts.summary()
}
