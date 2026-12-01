// SPDX-License-Identifier: GPL-2.0-or-later
module activityhistory

pub const cpu_limit = 64

pub struct CpuCounter {
pub mut:
	total u64
	idle  u64
	valid bool
}

pub struct CpuSnapshot {
pub mut:
	all   CpuCounter
	cores [cpu_limit]CpuCounter
	count int
}

pub struct Memory {
pub:
	total     u64
	free      u64
	available u64
	cached    u64
	slab      u64
	pressure  int = -1
}

pub fn (memory &Memory) used() u64 {
	return memory.total - memory.available
}

// Parse directly from borrowed procfs bytes: splitting lines or interpolating
// keys would allocate on every refresh of this manually freed application.
pub fn number(data string, start int) ?(u64, int) {
	mut at := start
	for at < data.len && (data[at] == ` ` || data[at] == `\t`) { at++ }
	begin := at
	mut value := u64(0)
	for at < data.len && data[at] >= `0` && data[at] <= `9` {
		digit := u64(data[at] - `0`)
		if value > (u64(-1) - digit) / 10 { return none }
		value = value * 10 + digit
		at++
	}
	if at == begin { return none }
	if at < data.len && data[at] != ` ` && data[at] != `\t` && data[at] != `\n` && data[at] != `\r` {
		return none
	}
	return value, at
}

pub fn field(data string, key string) ?u64 {
	mut start := 0
	for start < data.len {
		mut matches := start + key.len < data.len
		for j := 0; matches && j < key.len; j++ { matches = data[start + j] == key[j] }
		if matches && data[start + key.len] == `:` {
			value, _ := number(data, start + key.len + 1) or { return none }
			return value
		}
		for start < data.len && data[start] != `\n` { start++ }
		start++
	}
	return none
}

fn memory_bytes(data string, key string) ?u64 {
	kib := field(data, key)?
	if kib > max_u64 / 1024 { return none }
	return kib * 1024
}

pub fn memory_snapshot(data string, fallback_total u64, fallback_free u64) Memory {
	total := memory_bytes(data, 'MemTotal') or { fallback_total }
	reported_free := memory_bytes(data, 'MemFree') or { fallback_free }
	free_bytes := if reported_free <= total { reported_free } else { total }
	cached := memory_bytes(data, 'Cached') or { u64(0) }
	// Match btop's fallback on kernels without MemAvailable.
	available := memory_bytes(data, 'MemAvailable') or {
		if cached <= total - free_bytes { free_bytes + cached } else { free_bytes }
	}
	pressure := field(data, 'VinixMemoryPressure') or { u64(3) }
	return Memory{
		total:     total
		free:      free_bytes
		available: if available <= total { available } else { free_bytes }
		cached:    cached
		slab:      memory_bytes(data, 'Slab') or { u64(0) }
		pressure:  if pressure <= 2 { int(pressure) } else { -1 }
	}
}

pub fn cpu_snapshot(data string) CpuSnapshot {
	mut snapshot := CpuSnapshot{}
	mut start := 0
	for start < data.len {
		mut end := start
		for end < data.len && data[end] != `\n` { end++ }
		if end - start >= 5 && data[start] == `c` && data[start + 1] == `p` && data[start + 2] == `u` {
			mut at := start + 3
			mut core := -1
			if data[at] != ` ` && data[at] != `\t` {
				value, next := number(data, at) or {
					start = end + 1
					continue
				}
				if value >= cpu_limit {
					start = end + 1
					continue
				}
				core = int(value)
				at = next
			}
			mut fields := [8]u64{}
			mut count := 0
			for count < 8 {
				value, next := number(data, at) or { break }
				if next > end { break }
				fields[count] = value
				count++
				at = next
			}
			if count >= 4 {
				mut total := u64(0)
				mut valid := true
				for n in fields {
					if total > u64(-1) - n {
						valid = false
						break
					}
					total += n
				}
				if fields[3] > u64(-1) - fields[4] { valid = false }
				counter := CpuCounter{ total: total, idle: fields[3] + fields[4], valid: valid }
				if core == -1 {
					snapshot.all = counter
				} else {
					snapshot.cores[core] = counter
					if core + 1 > snapshot.count { snapshot.count = core + 1 }
				}
			}
		}
		start = end + 1
	}
	return snapshot
}

// A reset, a wrapped counter, or an unmeasured interval is a gap in history.
// Reporting the unsigned underflow as an enormous spike would be misleading.
pub fn rate(current u64, previous u64, elapsed_ms u64) ?f64 {
	if elapsed_ms == 0 || current < previous { return none }
	return f64(current - previous) * 1000.0 / f64(elapsed_ms)
}

pub fn cpu_percent(current CpuCounter, previous CpuCounter) ?f64 {
	if !current.valid || !previous.valid || current.total <= previous.total || current.idle < previous.idle {
		return none
	}
	total := current.total - previous.total
	idle := current.idle - previous.idle
	if idle > total { return none }
	return f64(total - idle) * 100.0 / f64(total)
}

pub fn io_counters(data string) ?[4]u64 {
	mut counters := [4]u64{}
	for index, key in ['disk_read_bytes', 'disk_write_bytes', 'net_recv_bytes', 'net_send_bytes']! {
		counters[index] = field(data, key)?
	}
	return counters
}
