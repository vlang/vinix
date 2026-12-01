// SPDX-License-Identifier: GPL-2.0-or-later
module main

import desktop.processexits

const activity_diagnostic_samples = 60

type ActivityExitRecord = processexits.Record

fn activity_exit_record(accounting_id u64) ?ActivityExitRecord {
	if accounting_id == 0 { return none }
	mut table := processexits.Table{}
	if !table.read() { return none }
	return ActivityExitRecord(table.find(accounting_id)?)
}

struct ActivityDiagnosticSample {
	at_ns           u64
	cpu_ns          u64
	gpu_ns          u64
	rss_bytes       u64
	received_bytes  ?u64
	sent_bytes      ?u64
	wakeups         ?u64
	idle_dispatches ?u64
}

struct ActivityDiagnostics {
mut:
	samples  [activity_diagnostic_samples]ActivityDiagnosticSample
	first_ns u64
	next     int
	count    int
}

fn (mut history ActivityDiagnostics) apply(row &ActivityRow, at_ns u64,
	io ActivityInspectorIoSnapshot, wakeups ?u64, idle_dispatches ?u64) {
	if at_ns == 0 { return }
	if history.count > 0 {
		latest := history.sample_at(0)
		if at_ns == latest.at_ns { return }
		if at_ns < latest.at_ns { history = ActivityDiagnostics{} }
	}
	if history.count == 0 { history.first_ns = at_ns }
	history.samples[history.next] = ActivityDiagnosticSample{
		at_ns:          at_ns
		cpu_ns:         row.cpu_time_ns
		gpu_ns:         row.gpu_time_ns
		rss_bytes:      row.memory_bytes
		received_bytes: if io.valid[4] { io.values[4] } else { none }
		sent_bytes:     if io.valid[5] { io.values[5] } else { none }
		wakeups:        wakeups
		idle_dispatches: idle_dispatches
	}
	history.next = (history.next + 1) % activity_diagnostic_samples
	if history.count < activity_diagnostic_samples { history.count++ }
}

fn (history &ActivityDiagnostics) sample_at(index int) ActivityDiagnosticSample {
	return history.samples[(history.next + activity_diagnostic_samples - index - 1) % activity_diagnostic_samples]
}

fn activity_cgroup_path(data string) string {
	if !data.starts_with('0::/') || data.len < 5 || data[data.len - 1] != `\n` {
		return ''
	}
	for index in 3 .. data.len - 1 {
		if data[index] < 0x20 || data[index] == 0x7f { return '' }
	}
	return unsafe { tos(data.str + 3, data.len - 4).clone() }
}

fn activity_diagnostic_counter(value ?u64) string {
	return if count := value { count.str() } else { tr('activity.inspector.io.unknown').clone() }
}

fn (mut inspector ActivityInspector) rebuild_diagnostics() {
	columns := if inspector.width > 160 { (inspector.width - 36) / 7 } else { 20 }
	activity_inspector_free_lines(mut inspector.diagnostic_lines)
	group := tr_fill('activity.inspector.resource_group', if inspector.cgroup != '' {
		inspector.cgroup
	} else {
		tr('activity.inspector.not_available')
	})
	activity_inspector_append_lines(mut inspector.diagnostic_lines, group, columns)
	unsafe { group.free() }
	if inspector.exited {
		activity_inspector_append_lines(mut inspector.diagnostic_lines, tr('activity.inspector.exited'), columns)
	}
	if final := inspector.final_usage {
		inspector.append_final_usage(final, columns)
	}
	if inspector.diagnostics.count > 0 {
		activity_inspector_append_lines(mut inspector.diagnostic_lines, tr('activity.inspector.history'), columns)
	}
	for index in 0 .. inspector.diagnostics.count {
		point := inspector.diagnostics.sample_at(index)
		at := activity_cpu_time_text(point.at_ns - inspector.diagnostics.first_ns)
		cpu := activity_cpu_time_text(point.cpu_ns)
		gpu := if point.gpu_ns != activity_gpu_unavailable {
			activity_cpu_time_text(point.gpu_ns)
		} else {
			tr('activity.inspector.io.unknown').clone()
		}
		rss := human_size(point.rss_bytes)
		received := activity_diagnostic_counter(point.received_bytes)
		sent := activity_diagnostic_counter(point.sent_bytes)
		wakeups := activity_diagnostic_counter(point.wakeups)
		timestamp := tr_fill('activity.inspector.history_time', at)
		usage := tr_fill3('activity.inspector.history_usage', cpu, gpu, rss)
		counters := tr_fill3('activity.inspector.history_counters', received, sent, wakeups)
		activity_inspector_append_lines(mut inspector.diagnostic_lines, timestamp, columns)
		activity_inspector_append_lines(mut inspector.diagnostic_lines, usage, columns)
		activity_inspector_append_lines(mut inspector.diagnostic_lines, counters, columns)
		if dispatches := point.idle_dispatches {
			count := dispatches.str()
			line := tr_fill('activity.inspector.idle_dispatches', count)
			activity_inspector_append_lines(mut inspector.diagnostic_lines, line, columns)
			unsafe {
				count.free()
				line.free()
			}
		}
		unsafe {
			at.free()
			cpu.free()
			gpu.free()
			rss.free()
			received.free()
			sent.free()
			wakeups.free()
			timestamp.free()
			usage.free()
			counters.free()
		}
	}
	inspector.clamp_scroll()
}

fn (mut inspector ActivityInspector) append_final_usage(record ActivityExitRecord, columns int) {
	cpu := activity_cpu_time_text(record.cpu_ns)
	gpu := if record.gpu_ns != activity_gpu_unavailable {
		activity_cpu_time_text(record.gpu_ns)
	} else {
		tr('activity.inspector.io.unknown').clone()
	}
	peak_rss := human_size(record.peak_rss_bytes)
	received := record.received_bytes.str()
	sent := record.sent_bytes.str()
	wakeups := record.wakeups.str()
	usage := tr_fill3('activity.inspector.final_usage', cpu, gpu, peak_rss)
	counters := tr_fill3('activity.inspector.history_counters', received, sent, wakeups)
	activity_inspector_append_lines(mut inspector.diagnostic_lines, usage, columns)
	activity_inspector_append_lines(mut inspector.diagnostic_lines, counters, columns)
	unsafe {
		cpu.free()
		gpu.free()
		peak_rss.free()
		received.free()
		sent.free()
		wakeups.free()
		usage.free()
		counters.free()
	}
}
