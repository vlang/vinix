// SPDX-License-Identifier: GPL-2.0-or-later
module main

import ui2

const activity_group_top = 38
const activity_group_height = 73
const activity_group_read_limit = 4096

struct ActivityGroupRow {
mut:
	path       string
	count      int
	cpu_ns     ?u64 = u64(0)
	gpu_ns     ?u64 = u64(0)
	rss_bytes  ?u64 = u64(0)
	count_text string
	cpu_text   string
	gpu_text   string
	rss_text   string
}

struct ActivityGroups {
mut:
	rows    []ActivityGroupRow
	skipped int
	buffer  []u8
}

fn activity_group_read(path string, data &u8, capacity int) int {
	fd := desktop_open_ro_nonblock(path)
	if fd < 0 { return 0 }
	defer { desktop_close(fd) }
	read := desktop_read(fd, data, u64(capacity))
	return if read > 0 && read < capacity { int(read) } else { 0 }
}

fn activity_group_accounting_id(status string, buffer &u8, capacity int) u64 {
	length := activity_group_read(status, buffer, capacity)
	data := unsafe { tos(buffer, length) }
	return activity_resource_field(data, 'VinixAccountingId') or { u64(0) }
}

fn activity_group_membership(proc_root string, row &ActivityRow, data &u8, capacity int) string {
	if row.accounting_id == 0 || row.pid <= 0 { return '' }
	status := '${proc_root}/${row.pid_text}/status'
	defer { unsafe { status.free() } }
	if activity_group_accounting_id(status, data, capacity) != row.accounting_id { return '' }
	membership := '${proc_root}/${row.pid_text}/cgroup'
	defer { unsafe { membership.free() } }
	length := activity_group_read(membership, data, capacity)
	path := activity_cgroup_path(unsafe { tos(data, length) })
	// A live PID match on both sides associates the group with the sampled
	// counters even if the original process exited while these files were read.
	if path != '' && activity_group_accounting_id(status, data, capacity) != row.accounting_id {
		unsafe { path.free() }
		return ''
	}
	return path
}

fn activity_group_sum(previous ?u64, value u64) ?u64 {
	total := previous?
	if total > max_u64 - value { return none }
	return total + value
}

// Takes ownership of the validated path. A complete path distinguishes groups
// that have the same name under different parents.
fn (mut groups ActivityGroups) add(path string, process &ActivityRow) {
	mut index := 0
	for index < groups.rows.len && groups.rows[index].path != path { index++ }
	if index == groups.rows.len {
		groups.rows << ActivityGroupRow{ path: path }
	} else {
		unsafe { path.free() }
	}
	mut row := &groups.rows[index]
	row.count++
	row.cpu_ns = activity_group_sum(row.cpu_ns, process.cpu_time_ns)
	row.rss_bytes = activity_group_sum(row.rss_bytes, process.memory_bytes)
	row.gpu_ns = if process.gpu_time_ns == activity_gpu_unavailable {
		none
	} else {
		activity_group_sum(row.gpu_ns, process.gpu_time_ns)
	}
}

fn activity_group_time(value ?u64) string {
	time := activity_cpu_time_text(value or { return '—' })
	defer { unsafe { time.free() } }
	return '${time} s'
}

fn (mut groups ActivityGroups) sample(monitor &ActivityMonitor, proc_root string) {
	groups.clear()
	if monitor.error != '' { return }
	if groups.buffer.len == 0 && monitor.rows.len > 0 {
		groups.buffer = []u8{len: activity_group_read_limit}
	}
	// The total includes processes beyond the snapshot capacity. Count those
	// alongside records for which membership cannot be verified.
	groups.skipped = if int(monitor.process_total) > monitor.rows.len {
		int(monitor.process_total) - monitor.rows.len
	} else {
		0
	}
	for index in 0 .. monitor.rows.len {
		process := &monitor.rows[index]
		path := activity_group_membership(proc_root, process, groups.buffer.data, groups.buffer.len)
		if path == '' {
			groups.skipped++
			continue
		}
		groups.add(path, process)
	}
	groups.rows.sort(a.path < b.path)
	for mut row in groups.rows {
		row.count_text = row.count.str()
		row.cpu_text = activity_group_time(row.cpu_ns)
		row.gpu_text = activity_group_time(row.gpu_ns)
		row.rss_text = if bytes := row.rss_bytes { human_size(bytes) } else { '—' }
	}
}

fn (mut groups ActivityGroups) clear() {
	for row in groups.rows {
		unsafe {
			row.path.free()
			row.count_text.free()
			row.cpu_text.free()
			row.gpu_text.free()
			row.rss_text.free()
		}
	}
	groups.skipped = 0
	groups.rows.clear()
	unsafe { groups.rows.flags |= .noslices }
}

fn (mut groups ActivityGroups) free() {
	groups.clear()
	unsafe {
		groups.rows.free()
		groups.buffer.free()
	}
}

fn (groups &ActivityGroups) content_height() int {
	return activity_group_top + activity_group_height * if groups.rows.len > 0 {
		groups.rows.len
	} else {
		1
	}
}

fn (groups &ActivityGroups) build(width int, height int, scroll int, viewport int) ui2.Element {
	pad := 12
	inner := if width > 2 * pad { width - 2 * pad } else { 1 }
	first := if scroll > activity_group_top {
		(scroll - activity_group_top) / activity_group_height
	} else {
		0
	}
	last := (scroll + viewport - activity_group_top) / activity_group_height + 1
	end := if last < groups.rows.len { last } else { groups.rows.len }
	mut children := frame_elements(2 + if end > first { (end - first) * 10 } else { 0 })
	if scroll < activity_group_top {
		if groups.skipped > 0 {
			count := groups.skipped.str()
			children << activity_resource_label(tr_fill('activity.groups.skipped', count), pad, 8, inner)
			unsafe { count.free() }
		} else {
			children << ui2.label('', tr('activity.groups.scope'), ui2.rect(f64(pad), 8, f64(inner), 22),
				ui2.TextStyle{ color: body_muted, size: 12 })
		}
	}
	if groups.rows.len == 0 {
		children << ui2.label('', tr('activity.resources.unavailable'), ui2.rect(f64(pad), f64(activity_group_top),
			f64(inner), 22), ui2.TextStyle{ color: body_muted, size: 12 })
	}
	for index := first; index < end; index++ {
		row := &groups.rows[index]
		y := activity_group_top + index * activity_group_height
		children << ui2.Element{
			...ui2.label('', row.path, ui2.rect(f64(pad), f64(y), f64(inner), 20), ui2.TextStyle{
				color: body_heading
				size:  12
				bold:  true
			})
			tooltip: row.path
		}
		values := [row.count_text, row.cpu_text, row.gpu_text, row.rss_text]!
		labels := ['activity.view.processes', 'activity.column.cpu_time', 'activity.column.gpu_time',
			'activity.groups.rss']!
		for metric, title in labels {
			x := pad + metric * inner / labels.len
			span := inner / labels.len
			children << ui2.label('', tr(title), ui2.rect(f64(x), f64(y + 20), f64(span), 18),
				ui2.TextStyle{ color: body_muted, size: 11 })
			children << ui2.label('', values[metric], ui2.rect(f64(x), f64(y + 38), f64(span), 20),
				ui2.TextStyle{ color: body_text, size: 12 })
		}
		children << ui2.view('', ui2.rect(f64(pad), f64(y + 66), f64(inner), 1), ui2.BoxStyle{ bg: body_rule }, [])
	}
	return ui2.view('activity.groups', ui2.rect(0, 0, f64(width), f64(height)), ui2.BoxStyle{ bg: app_surface }, children)
}
