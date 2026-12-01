// SPDX-License-Identifier: GPL-2.0-or-later
module activityhistory

pub const magic = 'VXAR001\n'
pub const sample_limit = 60
pub const field_count = 6
pub const record_size = 9 + 8 * field_count
pub const byte_limit = magic.len + sample_limit * record_size
pub const max_age_ms = u64(300_000)
pub const checkpoint_ms = u64(15_000)
const max_rate = u64(1 << 60)

pub struct Sample {
pub mut:
	wall_ms u64
	valid   u8
	values  [field_count]u64
}

pub struct Record {
pub mut:
	points [sample_limit]Sample
	count  int
}

pub fn wall_millis(seconds i64, nanos i64) u64 {
	if seconds <= 0 || u64(seconds) > (max_u64 - 999) / 1000 || nanos < 0 || nanos >= 1_000_000_000 {
		return 0
	}
	return u64(seconds) * 1000 + u64(nanos / 1_000_000)
}

pub fn (mut point Sample) set(metric int, value f64) {
	limit := if metric < 2 { 100.0 } else { f64(max_rate) }
	if !(value >= 0 && value <= limit) { return }
	point.values[metric] = u64(if metric < 2 { value * 100.0 + 0.5 } else { value })
	point.valid |= u8(1 << metric)
}

pub fn (mut record Record) append(point Sample) {
	if record.count == sample_limit {
		for i in 1 .. sample_limit { record.points[i - 1] = record.points[i] }
		record.count--
	}
	record.points[record.count] = point
	record.count++
}

pub fn (mut record Record) prune(wall_ms u64) {
	mut count := 0
	for i in 0 .. record.count {
		point := record.points[i]
		if point.wall_ms < wall_ms && wall_ms - point.wall_ms <= max_age_ms {
			record.points[count] = point
			count++
		}
	}
	record.count = count
}

fn put(mut bytes []u8, value u64) {
	for i in 0 .. 8 { bytes << u8(value >> (i * 8)) }
}

fn get(bytes []u8, start int) u64 {
	mut value := u64(0)
	for i in 0 .. 8 { value |= u64(bytes[start + i]) << (i * 8) }
	return value
}

pub fn (record &Record) encode() []u8 {
	mut bytes := []u8{cap: magic.len + record.count * record_size}
	for byte in magic { bytes << byte }
	for i in 0 .. record.count {
		point := record.points[i]
		put(mut bytes, point.wall_ms)
		bytes << point.valid
		for value in point.values { put(mut bytes, value) }
	}
	return bytes
}

pub fn decode(bytes []u8) ?Record {
	if bytes.len < magic.len || bytes.len > byte_limit || (bytes.len - magic.len) % record_size != 0 {
		return none
	}
	for i, byte in magic {
		if bytes[i] != byte { return none }
	}
	mut record := Record{}
	mut previous := u64(0)
	for start := magic.len; start < bytes.len; start += record_size {
		mut point := Sample{ wall_ms: get(bytes, start), valid: bytes[start + 8] }
		if point.wall_ms <= previous || point.valid >> field_count != 0 { return none }
		previous = point.wall_ms
		for metric in 0 .. field_count {
			value := get(bytes, start + 9 + 8 * metric)
			limit := if metric < 2 { u64(10_000) } else { max_rate }
			if value > limit || (point.valid & u8(1 << metric) == 0 && value != 0) { return none }
			point.values[metric] = value
		}
		record.points[record.count] = point
		record.count++
	}
	return record
}
