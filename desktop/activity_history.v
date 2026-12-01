// SPDX-License-Identifier: GPL-2.0-or-later
module main

import desktop.activityhistory

const activity_history_magic = activityhistory.magic
const activity_history_record_size = activityhistory.record_size
const activity_history_limit = activityhistory.byte_limit
const activity_history_max_age_ms = activityhistory.max_age_ms

type ActivityHistorySample = activityhistory.Sample
type ActivityHistoryRecord = activityhistory.Record

fn activity_history_time() u64 {
	seconds, nanos := desktop_realtime()
	return activityhistory.wall_millis(seconds, nanos)
}

fn (r &ActivityResources) encode_history(now_ms u64, wall_ms u64) []u8 {
	mut record := &activityhistory.Record{}
	defer { unsafe { free(record) } }
	if now_ms == 0 || wall_ms == 0 { return record.encode() }
	// These chart references are borrowed only during encoding.
	histories := unsafe {
		[&r.cpu_history, &r.memory_history, &r.disk_read_history, &r.disk_write_history,
			&r.net_recv_history, &r.net_send_history]!
	}
	for position in 0 .. r.cpu_history.count {
		at := r.cpu_history.times[r.cpu_history.index(position)]
		if at > now_ms || now_ms - at > activity_history_max_age_ms || now_ms - at >= wall_ms {
			continue
		}
		mut sample := activityhistory.Sample{ wall_ms: wall_ms - (now_ms - at) }
		for metric, history in histories {
			if position >= history.count { continue }
			i := history.index(position)
			if !history.valid[i] || history.times[i] != at { continue }
			sample.set(metric, history.values[i])
		}
		record.append(sample)
	}
	return record.encode()
}

fn activity_history_decode(bytes []u8) ?ActivityHistoryRecord {
	return activityhistory.decode(bytes)
}

fn (mut r ActivityResources) reset_aggregate_history() {
	r.cpu_history = ActivityResourceHistory{}
	r.memory_history = ActivityResourceHistory{}
	r.disk_read_history = ActivityResourceHistory{}
	r.disk_write_history = ActivityResourceHistory{}
	r.net_recv_history = ActivityResourceHistory{}
	r.net_send_history = ActivityResourceHistory{}
}

fn (mut r ActivityResources) append_history_sample(point ActivityHistorySample, at u64) {
	r.cpu_history.append(f64(point.values[0]) / 100, at, point.valid & 1 != 0)
	r.memory_history.append(f64(point.values[1]) / 100, at, point.valid & 2 != 0)
	r.disk_read_history.append(f64(point.values[2]), at, point.valid & 4 != 0)
	r.disk_write_history.append(f64(point.values[3]), at, point.valid & 8 != 0)
	r.net_recv_history.append(f64(point.values[4]), at, point.valid & 16 != 0)
	r.net_send_history.append(f64(point.values[5]), at, point.valid & 32 != 0)
}

fn (mut r ActivityResources) restore_history(record &ActivityHistoryRecord, now_ms u64, wall_ms u64) {
	// Restore chart points only. Live cumulative counters establish a separate
	// baseline so neither another session nor a reboot can create a rate spike.
	mut restored := false
	for i in 0 .. record.count {
		point := record.points[i]
		if wall_ms <= point.wall_ms { continue }
		age := wall_ms - point.wall_ms
		if age <= 1 || age > activity_history_max_age_ms || age >= now_ms { continue }
		r.append_history_sample(point, now_ms - age)
		restored = true
	}
	// A missing interval must not connect the earlier and new memory samples.
	if restored {
		r.append_history_sample(ActivityHistorySample{}, now_ms - 1)
	}
}
