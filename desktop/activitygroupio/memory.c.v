// SPDX-License-Identifier: GPL-2.0-or-later
module activitygroupio

import desktop.activityhistory

// The pressure file uses the controller's maintenance snapshot. Reading
// memory.current instead would walk process page tables on every refresh.
pub fn charged_memory_bytes(directory int, device u64, buffer &u8) ?u64 {
	data := verified_control_text(directory, c'resource.pressure', device, buffer, 768)?
	mut current := ?u64(none)
	mut start := 0
	field := 'memory_current '
	for end, byte in data {
		if byte != `\n` { continue }
		line := unsafe { tos(data.str + start, end - start) }
		start = end + 1
		if !line.starts_with(field) { continue }
		if current != none { return none }
		value, next := activityhistory.number(line, field.len)?
		if next != line.len { return none }
		current = value
	}
	if start != data.len { return none }
	return current
}
