// SPDX-License-Identifier: GPL-2.0-or-later
module main

import desktop.processexits

const max_task_signal = 64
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
	if signal > max_task_signal || (signal != 0 && code != 0) || (signal == 0 && record.status & 0x80 != 0) {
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

struct SignalCount {
	signal int
	count  int
}

fn signal_counts(counts [max_task_signal + 1]int) []SignalCount {
	mut rows := []SignalCount{}
	for signal, count in counts {
		if count != 0 { rows << SignalCount{signal, count} }
	}
	return rows
}

struct FailureSummary {
	version      int = 1
	nonzero_exits int
	signal_deaths []SignalCount
}

struct FailureCounts {
mut:
	nonzero_exits int
	signals       [max_task_signal + 1]int
}

fn (mut counts FailureCounts) add(record processexits.Record, window UptimeWindow) {
	if !window.includes(record.at_ns) { return }
	status := failure_status(record) or { return }
	if status.signal == 0 {
		counts.nonzero_exits++
	} else {
		counts.signals[status.signal]++
	}
}

fn (counts &FailureCounts) summary() FailureSummary {
	return FailureSummary{nonzero_exits: counts.nonzero_exits, signal_deaths: signal_counts(counts.signals)}
}

fn summarize_failures(args []string) !FailureSummary {
	window := export_uptime(args, failure_export_usage)!
	mut table := processexits.Table{}
	if !table.read() { return error('cannot read the retained process exit table') }
	mut counts := FailureCounts{}
	for index in 0 .. table.len() { counts.add(table.at(index), window) }
	return counts.summary()
}
