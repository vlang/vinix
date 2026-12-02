// SPDX-License-Identifier: GPL-2.0-or-later
module activitygroupio

import desktop.activityhistory

pub enum MemoryPressure {
	normal
	warning
	critical
}

pub struct PressureSummary {
pub:
	memory       MemoryPressure
	cpu_throttles u64
	io_throttles  u64
}

pub struct PressureSnapshot {
pub:
	memory_bytes      ?u64
	memory_peak_bytes ?u64
	memory            MemoryControls
	swap_limit_events ?u64
	summary           ?PressureSummary
}

pub struct MemoryControls {
pub:
	// The controller uses max_u64 for an unlimited threshold or limit.
	high_bytes   ?u64
	max_bytes    ?u64
	high_events  ?u64
	max_events   ?u64
}

pub struct MemoryOomEvents {
pub:
	events       ?u64
	kill_targets ?u64
}

pub enum MemoryOomPolicy {
	largest_process
	whole_group
}

pub struct SwapSnapshot {
pub:
	bytes     ?u64
	max_bytes ?u64
}

fn control_line_number(data string, start int) ?u64 {
	if data.len < start + 2 || data[start] < `0` || data[start] > `9` { return none }
	value, end := activityhistory.number(data, start)?
	if end != data.len - 1 || data[end] != `\n` { return none }
	return value
}

fn control_field(data string, prefix string) ?string {
	mut field := ?string(none)
	mut start := 0
	for end, byte in data {
		if byte != `\n` { continue }
		line := unsafe { tos(data.str + start, end - start) }
		start = end + 1
		if !line.starts_with(prefix) { continue }
		if field != none || line.len == prefix.len { return none }
		field = unsafe { tos(line.str + prefix.len, line.len - prefix.len) }
	}
	return field
}

fn control_number(data string, prefix string) ?u64 {
	field := control_field(data, prefix)?
	if field[0] < `0` || field[0] > `9` { return none }
	value, end := activityhistory.number(field, 0)?
	if end != field.len { return none }
	return value
}

fn pressure_summary(data string) ?PressureSummary {
	level := control_field(data, 'level ')?
	memory := match level {
		'normal' { MemoryPressure.normal }
		'warning' { MemoryPressure.warning }
		'critical' { MemoryPressure.critical }
		else { return none }
	}
	return PressureSummary{
		memory: memory
		cpu_throttles: control_number(data, 'cpu_throttled_events ')?
		io_throttles: control_number(data, 'io_throttled_events ')?
	}
}

// Use one maintenance snapshot for charged memory, its controls and pressure.
// Reading memory.current would walk process page tables on every refresh.
pub fn pressure_snapshot(directory int, device u64, buffer &u8) ?PressureSnapshot {
	data := verified_control_text(directory, c'resource.pressure', device, buffer, 768)?
	if data.len == 0 || data[data.len - 1] != `\n` { return none }
	return PressureSnapshot{
		memory_bytes: control_number(data, 'memory_current ')
		memory_peak_bytes: control_number(data, 'memory_peak ')
		memory: MemoryControls{
			high_bytes: control_number(data, 'memory_high ')
			max_bytes: control_number(data, 'memory_max ')
			high_events: control_number(data, 'memory_high_events ')
			max_events: control_number(data, 'memory_max_events ')
		}
		swap_limit_events: control_number(data, 'swap_max_events ')
		summary: pressure_summary(data)
	}
}

pub fn charged_memory_bytes(directory int, device u64, buffer &u8) ?u64 {
	snapshot := pressure_snapshot(directory, device, buffer)?
	return snapshot.memory_bytes
}

pub fn memory_oom_events(directory int, device u64, buffer &u8) MemoryOomEvents {
	// The global cgroup root has no memory.events file.
	data := verified_control_text(directory, c'memory.events', device, buffer, 256) or {
		return MemoryOomEvents{}
	}
	return parse_memory_oom_events(data)
}

fn parse_memory_oom_events(data string) MemoryOomEvents {
	if data.len == 0 || data[data.len - 1] != `\n` { return MemoryOomEvents{} }
	return MemoryOomEvents{
		events: control_number(data, 'oom ')
		kill_targets: control_number(data, 'oom_kill ')
	}
}

pub fn memory_oom_policy(directory int, device u64, buffer &u8) ?MemoryOomPolicy {
	// The global cgroup root has no per-group OOM policy.
	data := verified_control_text(directory, c'memory.oom.group', device, buffer, 3)?
	return match data {
		'0\n' { MemoryOomPolicy.largest_process }
		'1\n' { MemoryOomPolicy.whole_group }
		else { none }
	}
}

pub fn swap_snapshot(directory int, device u64, root_path bool, buffer &u8) SwapSnapshot {
	maximum := verified_control_text(directory, c'memory.swap.max', device, buffer, 32)
	if root_path && maximum == none {
		// The global root has no swap limit and obtaining its usage walks
		// process page tables. A real group at a namespace root has both.
		return SwapSnapshot{}
	}
	limit := if data := maximum {
		if data == 'max\n' { ?u64(max_u64) } else { control_line_number(data, 0) }
	} else {
		none
	}
	bytes := if data := verified_control_text(directory, c'memory.swap.current', device, buffer, 32) {
		control_line_number(data, 0)
	} else {
		none
	}
	return SwapSnapshot{bytes: bytes, max_bytes: limit}
}
