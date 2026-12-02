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
	memory_bytes ?u64
	memory       MemoryControls
	summary      ?PressureSummary
}

pub struct MemoryControls {
pub:
	// The controller uses max_u64 for an unlimited threshold or limit.
	high_bytes   ?u64
	max_bytes    ?u64
	high_events  ?u64
	max_events   ?u64
}

fn pressure_field(data string, prefix string) ?string {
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

fn pressure_number(data string, prefix string) ?u64 {
	field := pressure_field(data, prefix)?
	if field[0] < `0` || field[0] > `9` { return none }
	value, end := activityhistory.number(field, 0)?
	if end != field.len { return none }
	return value
}

fn pressure_summary(data string) ?PressureSummary {
	level := pressure_field(data, 'level ')?
	memory := match level {
		'normal' { MemoryPressure.normal }
		'warning' { MemoryPressure.warning }
		'critical' { MemoryPressure.critical }
		else { return none }
	}
	return PressureSummary{
		memory: memory
		cpu_throttles: pressure_number(data, 'cpu_throttled_events ')?
		io_throttles: pressure_number(data, 'io_throttled_events ')?
	}
}

// Use one maintenance snapshot for charged memory, its controls and pressure.
// Reading memory.current would walk process page tables on every refresh.
pub fn pressure_snapshot(directory int, device u64, buffer &u8) ?PressureSnapshot {
	data := verified_control_text(directory, c'resource.pressure', device, buffer, 768)?
	if data.len == 0 || data[data.len - 1] != `\n` { return none }
	return PressureSnapshot{
		memory_bytes: pressure_number(data, 'memory_current ')
		memory: MemoryControls{
			high_bytes: pressure_number(data, 'memory_high ')
			max_bytes: pressure_number(data, 'memory_max ')
			high_events: pressure_number(data, 'memory_high_events ')
			max_events: pressure_number(data, 'memory_max_events ')
		}
		summary: pressure_summary(data)
	}
}

pub fn charged_memory_bytes(directory int, device u64, buffer &u8) ?u64 {
	snapshot := pressure_snapshot(directory, device, buffer)?
	return snapshot.memory_bytes
}
