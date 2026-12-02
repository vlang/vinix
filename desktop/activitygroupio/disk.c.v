// SPDX-License-Identifier: GPL-2.0-or-later
module activitygroupio

import desktop.activityhistory

#include <unistd.h>

// Vinix accounts for at most 32 devices per group. The longest possible
// io.stat line takes 121 bytes, including its newline.
const disk_stat_devices = 32
pub const disk_stat_read_limit = 4096

pub struct DiskBytes {
pub mut:
	read  u64
	write u64
}

fn disk_stat_row(line string) ?(u64, DiskBytes) {
	colon := line.index_u8(`:`)
	if colon < 1 || colon + 1 >= line.len || line[0] < `0` || line[0] > `9` || line[colon + 1] < `0`
		|| line[colon + 1] > `9` {
		return none
	}
	major, end := activityhistory.number(unsafe { tos(line.str, colon) }, 0)?
	minor, start := activityhistory.number(line, colon + 1)?
	if end != colon || major > 0xfff || minor > 0xfffff { return none }
	mut at := start
	mut values := [4]u64{}
	for index, field in [' rbytes=', ' wbytes=', ' rios=', ' wios=']! {
		begin := at + field.len
		if begin >= line.len || unsafe { tos(line.str + at, field.len) } != field
			|| line[begin] < `0` || line[begin] > `9` {
			return none
		}
		value, next := activityhistory.number(line, begin)?
		values[index] = value
		at = next
	}
	if at != line.len { return none }
	return (major << 20) | minor, DiskBytes{ read: values[0], write: values[1] }
}

fn parse_disk_stat(data string) ?DiskBytes {
	mut total := DiskBytes{}
	mut devices := [disk_stat_devices]u64{}
	mut count := 0
	mut start := 0
	for end, byte in data {
		if byte != `\n` { continue }
		if count == devices.len { return none }
		device, bytes := disk_stat_row(unsafe { tos(data.str + start, end - start) })?
		for index in 0 .. count {
			if devices[index] == device { return none }
		}
		if total.read > max_u64 - bytes.read || total.write > max_u64 - bytes.write { return none }
		devices[count] = device
		count++
		total.read += bytes.read
		total.write += bytes.write
		start = end + 1
	}
	if start != data.len { return none }
	return total
}

// disk_bytes reports cumulative read/write bytes for the group and descendants.
pub fn disk_bytes(directory int, device u64, root_path bool, buffer &u8, capacity int) ?DiskBytes {
	if capacity < disk_stat_read_limit { return none }
	if root_path {
		// The global root's empty io.stat is a placeholder. A real group
		// viewed at its namespace root has both files and may have no I/O.
		limit := open_verified_control(directory, c'io.max', device)?
		C.close(limit)
	}
	data := verified_control_text(directory, c'io.stat', device, buffer, disk_stat_read_limit)?
	return parse_disk_stat(data)
}
