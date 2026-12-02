// SPDX-License-Identifier: GPL-2.0-or-later
module activitygroupio

import desktop.activityhistory

#include <unistd.h>

// Vinix accounts for at most 32 devices per group. Each row of io.stat
// or io.max fits in 121 bytes, including its newline.
const disk_controller_devices = 32
pub const disk_stat_read_limit = 4096

pub struct DiskIo {
pub mut:
	read_bytes  u64
	write_bytes u64
	read_ops    u64
	write_ops   u64
}

fn disk_device_prefix(line string) ?(u64, int) {
	colon := line.index_u8(`:`)
	if colon < 1 || colon + 1 >= line.len || line[0] < `0` || line[0] > `9` || line[colon + 1] < `0`
		|| line[colon + 1] > `9` {
		return none
	}
	major, end := activityhistory.number(unsafe { tos(line.str, colon) }, 0)?
	minor, start := activityhistory.number(line, colon + 1)?
	if end != colon || major > 0xfff || minor > 0xfffff { return none }
	return (major << 20) | minor, start
}

fn disk_stat_row(line string) ?(u64, DiskIo) {
	device, start := disk_device_prefix(line)?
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
	return device, DiskIo{
		read_bytes:  values[0]
		write_bytes: values[1]
		read_ops:    values[2]
		write_ops:   values[3]
	}
}

fn parse_disk_stat(data string) ?DiskIo {
	mut total := DiskIo{}
	mut devices := [disk_controller_devices]u64{}
	mut count := 0
	mut start := 0
	for end, byte in data {
		if byte != `\n` { continue }
		if count == devices.len { return none }
		device, io := disk_stat_row(unsafe { tos(data.str + start, end - start) })?
		for index in 0 .. count {
			if devices[index] == device { return none }
		}
		if total.read_bytes > max_u64 - io.read_bytes || total.write_bytes > max_u64 - io.write_bytes
			|| total.read_ops > max_u64 - io.read_ops || total.write_ops > max_u64 - io.write_ops {
			return none
		}
		devices[count] = device
		count++
		total.read_bytes += io.read_bytes
		total.write_bytes += io.write_bytes
		total.read_ops += io.read_ops
		total.write_ops += io.write_ops
		start = end + 1
	}
	if start != data.len { return none }
	return total
}

// disk_io reports cumulative bytes and completed operations for the group and descendants.
pub fn disk_io(directory int, device u64, root_path bool, buffer &u8, capacity int) ?DiskIo {
	if capacity < disk_stat_read_limit { return none }
	if root_path {
		// The global root's empty io.stat is a placeholder. A verified
		// cpu.max can also identify a real group when io.max is unavailable.
		limit := open_verified_control(directory, c'io.max', device) or {
			open_verified_control(directory, c'cpu.max', device)?
		}
		C.close(limit)
	}
	data := verified_control_text(directory, c'io.stat', device, buffer, disk_stat_read_limit)?
	return parse_disk_stat(data)
}

fn disk_limit_row(line string) ?(u64, bool) {
	device, start := disk_device_prefix(line)?
	mut at := start
	mut limited := false
	for field in [' rbps=', ' wbps=', ' riops=', ' wiops=']! {
		begin := at + field.len
		if begin >= line.len || unsafe { tos(line.str + at, field.len) } != field {
			return none
		}
		if begin + 3 <= line.len && unsafe { tos(line.str + begin, 3) } == 'max' {
			at = begin + 3
			continue
		}
		if line[begin] < `0` || line[begin] > `9` { return none }
		rate, next := activityhistory.number(line, begin)?
		if rate == 0 { return none }
		limited = true
		at = next
	}
	if at != line.len { return none }
	return device, limited
}

fn parse_disk_limit_devices(data string) ?int {
	mut devices := [disk_controller_devices]u64{}
	mut count := 0
	mut limited_devices := 0
	mut start := 0
	for end, byte in data {
		if byte != `\n` { continue }
		if count == devices.len { return none }
		device, limited := disk_limit_row(unsafe { tos(data.str + start, end - start) })?
		for index in 0 .. count {
			if devices[index] == device { return none }
		}
		devices[count] = device
		count++
		if limited { limited_devices++ }
		start = end + 1
	}
	if start != data.len { return none }
	return limited_devices
}

// Count devices with a finite local byte or operation rate in io.max.
pub fn disk_limit_devices(directory int, device u64, buffer &u8, capacity int) ?int {
	if capacity < disk_stat_read_limit { return none }
	data := verified_control_text(directory, c'io.max', device, buffer, disk_stat_read_limit)?
	return parse_disk_limit_devices(data)
}
