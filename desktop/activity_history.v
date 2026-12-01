// SPDX-License-Identifier: GPL-2.0-or-later
module main

const activity_history_magic = 'VXAR001\n'
const activity_history_fields = 6
const activity_history_record_size = 9 + 8 * activity_history_fields
const activity_history_limit = activity_history_magic.len + activity_resource_samples * activity_history_record_size
const activity_history_max_age_ms = u64(300_000)
const activity_history_save_interval_ms = u64(15_000)
const activity_history_max_rate = u64(1 << 60)

struct ActivityHistorySample {
mut:
	wall_ms u64
	valid   u8
	values  [activity_history_fields]u64
}

struct ActivityHistoryRecord {
mut:
	points [activity_resource_samples]ActivityHistorySample
	count  int
}

fn activity_history_time() u64 {
	seconds, nanos := desktop_realtime()
	if seconds <= 0 || u64(seconds) > (max_u64 - 999) / 1000 || nanos < 0 || nanos >= 1_000_000_000 {
		return 0
	}
	return u64(seconds) * 1000 + u64(nanos / 1_000_000)
}

fn activity_history_put(mut bytes []u8, value u64) {
	for i in 0 .. 8 { bytes << u8(value >> (i * 8)) }
}

fn activity_history_get(bytes []u8, start int) u64 {
	mut value := u64(0)
	for i in 0 .. 8 { value |= u64(bytes[start + i]) << (i * 8) }
	return value
}

fn (r &ActivityResources) encode_history(now_ms u64, wall_ms u64) []u8 {
	mut bytes := []u8{cap: activity_history_limit}
	for byte in activity_history_magic { bytes << byte }
	if now_ms == 0 || wall_ms == 0 { return bytes }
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
		mut sample := ActivityHistorySample{ wall_ms: wall_ms - (now_ms - at) }
		for metric, history in histories {
			if position >= history.count { continue }
			i := history.index(position)
			if !history.valid[i] || history.times[i] != at { continue }
			value := history.values[i]
			limit := if metric < 2 { 100.0 } else { f64(activity_history_max_rate) }
			if !(value >= 0 && value <= limit) { continue }
			sample.values[metric] = u64(if metric < 2 { value * 100.0 + 0.5 } else { value })
			sample.valid |= u8(1 << metric)
		}
		activity_history_put(mut bytes, sample.wall_ms)
		bytes << sample.valid
		for value in sample.values { activity_history_put(mut bytes, value) }
	}
	return bytes
}

fn activity_history_decode(bytes []u8) ?ActivityHistoryRecord {
	if bytes.len < activity_history_magic.len || bytes.len > activity_history_limit
		|| (bytes.len - activity_history_magic.len) % activity_history_record_size != 0 {
		return none
	}
	for i, byte in activity_history_magic {
		if bytes[i] != byte { return none }
	}
	mut record := ActivityHistoryRecord{}
	mut previous := u64(0)
	for start := activity_history_magic.len; start < bytes.len; start += activity_history_record_size {
		mut point := ActivityHistorySample{
			wall_ms: activity_history_get(bytes, start)
			valid:   bytes[start + 8]
		}
		if point.wall_ms <= previous || point.valid >> activity_history_fields != 0 { return none }
		previous = point.wall_ms
		for metric in 0 .. activity_history_fields {
			value := activity_history_get(bytes, start + 9 + 8 * metric)
			limit := if metric < 2 { u64(10_000) } else { activity_history_max_rate }
			if value > limit || (point.valid & u8(1 << metric) == 0 && value != 0) { return none }
			point.values[metric] = value
		}
		record.points[record.count] = point
		record.count++
	}
	return record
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
	for i in 0 .. record.count {
		point := record.points[i]
		if wall_ms <= point.wall_ms { continue }
		age := wall_ms - point.wall_ms
		if age <= 1 || age > activity_history_max_age_ms || age >= now_ms { continue }
		r.append_history_sample(point, now_ms - age)
	}
	// A missing interval must not connect the earlier and new memory samples.
	if r.cpu_history.count > 0 { r.append_history_sample(ActivityHistorySample{}, now_ms - 1) }
}
