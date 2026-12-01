// SPDX-License-Identifier: GPL-2.0-or-later
module main

fn test_activity_history_is_bounded_and_retains_valid_zeroes() {
	mut history := ActivityDiagnostics{}
	mut row := ActivityRow{ pid: 42, memory_bytes: 4096 }
	io := activity_inspector_io_snapshot('net_recv_bytes: 0\n', true)
	for index in 1 .. activity_diagnostic_samples + 5 {
		row.cpu_time_ns = u64(index * 100)
		history.apply(&row, u64(index), io, u64(index), u64(0))
	}
	assert history.count == activity_diagnostic_samples
	assert history.first_ns == 1
	point := history.sample_at(0)
	assert point.at_ns == activity_diagnostic_samples + 4
	assert point.cpu_ns == row.cpu_time_ns
	assert point.gpu_ns == activity_gpu_unavailable
	assert point.rss_bytes == 4096
	assert (point.received_bytes or { u64(9) }) == 0
	assert point.sent_bytes == none
	assert (point.wakeups or { u64(0) }) == point.at_ns
	assert (point.idle_dispatches or { u64(9) }) == 0
	assert history.sample_at(history.count - 1).at_ns == 5
	history.apply(&row, point.at_ns, ActivityInspectorIoSnapshot{}, none, none)
	assert history.sample_at(0).received_bytes != none
	history.apply(&row, 1, ActivityInspectorIoSnapshot{}, none, none)
	assert history.count == 1
	assert history.sample_at(0).wakeups == none
	assert history.sample_at(0).idle_dispatches == none
}

fn test_activity_history_keeps_last_sample_on_exit_and_does_not_follow_reused_pid() {
	mut app := ActivityApp{}
	defer { app.close_app() }
	app.inspector.pid = 42
	app.inspector.accounting_id = 100
	app.inspector.width = 1000
	app.inspector.cgroup = '/workload/team'.clone()
	app.inspector.diagnostics.apply(&ActivityRow{ pid: 42, accounting_id: 100, cpu_time_ns: 20 }, 1000,
		activity_inspector_io_snapshot('net_send_bytes: 16\n', true), u64(3), u64(0))
	app.monitor.process_total = 1
	app.refresh_inspector()
	assert !app.inspector.exited
	app.monitor.rows << ActivityRow{ pid: 42, accounting_id: 101, cpu_time_ns: 500 }
	app.refresh_inspector()
	assert app.inspector.exited
	assert app.inspector.diagnostics.count == 1
	assert app.inspector.diagnostics.sample_at(0).cpu_ns == 20
	assert app.inspector.handle(activity_inspect_diagnostics)
	joined := app.inspector.diagnostic_lines.join('\n')
	defer { unsafe { joined.free() } }
	assert joined.contains('/workload/team')
	assert joined.contains(tr('activity.inspector.exited'))
	dispatches := tr_fill('activity.inspector.idle_dispatches', '0')
	defer { unsafe { dispatches.free() } }
	assert joined.contains(dispatches)
}

fn test_activity_resource_group_rejects_incomplete_or_multiline_data() {
	plain := activity_cgroup_path('0::/\n')
	nested := activity_cgroup_path('0::/services/updates\n')
	defer { unsafe {
		plain.free()
		nested.free()
	}
	 }
	assert plain == '/'
	assert nested == '/services/updates'
	assert activity_cgroup_path('0::/missing-newline') == ''
	assert activity_cgroup_path('0::/one\n/another\n') == ''
	assert activity_cgroup_path('0::/escape\x1b\n') == ''
	assert activity_cgroup_path('0::invalid\n') == ''
}
