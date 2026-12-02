// SPDX-License-Identifier: GPL-2.0-or-later
module activitygroupio

import desktop.activityhistory

#include <fcntl.h>
#include <sys/stat.h>
#include <unistd.h>

fn C.fstat(int, &C.stat) int
fn C.openat(int, &char, int, ...int) int
fn C.read(int, voidptr, uint) int

struct OpenHow {
	flags   u64
	mode    u64
	resolve u64
}

pub fn open_directory(path string) int {
	// Traversal and control-file access do not require reading a directory.
	access := $if linux { C.O_PATH } $else { C.O_RDONLY }
	return C.open(&char(path.str), access | C.O_DIRECTORY | C.O_NOFOLLOW | C.O_CLOEXEC)
}

// Control files inherit the identity of the pinned cgroup directory. Refuse
// nested mounts, including a same-filesystem bind over a single control file.
pub fn open_control(directory int, name &char) int {
	flags := C.O_RDONLY | C.O_NONBLOCK | C.O_NOFOLLOW | C.O_CLOEXEC
	$if linux {
		// openat2 is 437 on both desktop targets. NO_XDEV also rejects binds.
		how := OpenHow{ flags: u64(flags), resolve: 0x01 | 0x04 }
		return unsafe { int(C.syscall(437, directory, name, &how, u64(sizeof(OpenHow)))) }
	} $else {
		return C.openat(directory, name, flags)
	}
}

fn open_verified_control(directory int, name &char, device u64) ?int {
	fd := open_control(directory, name)
	if fd < 0 { return none }
	mut stat := C.stat{}
	if C.fstat(fd, unsafe { &stat }) != 0 || u64(stat.st_dev) != device
		|| stat.st_mode & C.S_IFMT != C.S_IFREG {
		C.close(fd)
		return none
	}
	return fd
}

fn verified_control_text(directory int, name &char, device u64, buffer &u8, capacity int) ?string {
	fd := open_verified_control(directory, name, device)?
	defer { C.close(fd) }
	length := C.read(fd, buffer, u32(capacity))
	if length < 0 || length >= capacity { return none }
	return unsafe { tos(buffer, length) }
}

pub struct CpuTimes {
pub:
	usage_ns     ?u64
	user_ns      ?u64
	system_ns    ?u64
	throttled_ns ?u64
	periods_elapsed ?u64
}

pub struct CpuLimit {
pub:
	// An absent quota within a verified limit means cpu.max says "max".
	quota_us  ?u64
	period_us u64
}

pub fn cpu_limit(directory int, device u64, buffer &u8) ?CpuLimit {
	return parse_cpu_limit(verified_control_text(directory, c'cpu.max', device, buffer, 64)?)
}

fn parse_cpu_limit(data string) ?CpuLimit {
	mut quota := ?u64(none)
	mut separator := 3
	if !data.starts_with('max ') {
		if data.len == 0 || data[0] < `0` || data[0] > `9` { return none }
		value, end := activityhistory.number(data, 0)?
		if value < 1000 || value > max_u64 / 1000 { return none }
		quota = value
		separator = end
	}
	start := separator + 1
	if start >= data.len || data[separator] != ` ` || data[start] < `0` || data[start] > `9` {
		return none
	}
	period, end := activityhistory.number(data, start)?
	if period < 1000 || period > 1_000_000 || end != data.len - 1 || data[end] != `\n` {
		return none
	}
	return CpuLimit{quota_us: quota, period_us: period}
}

pub fn cpu_times(directory int, device u64, root_path bool, buffer &u8) CpuTimes {
	if root_path {
		// Vinix's global cgroup root publishes placeholder cpu.stat and has
		// no cpu.max. A namespace root inside a real group still has both.
		limit := open_control(directory, c'cpu.max')
		if limit < 0 { return CpuTimes{} }
		C.close(limit)
	}
	data := verified_control_text(directory, c'cpu.stat', device, buffer, 256) or { return CpuTimes{} }
	return CpuTimes{
		usage_ns: cpu_stat_usage(data)
		user_ns: cpu_stat_time(data, 'user_usec ')
		system_ns: cpu_stat_time(data, 'system_usec ')
		throttled_ns: cpu_stat_time(data, 'throttled_usec ')
		periods_elapsed: cpu_stat_counter(data, 'nr_periods ')
	}
}

fn cpu_stat_usage(data string) ?u64 {
	if !data.starts_with('usage_usec ') { return none }
	microseconds, end := activityhistory.number(data, 11)?
	if end >= data.len || data[end] != `\n` || microseconds > max_u64 / 1000 { return none }
	return microseconds * 1000
}

fn cpu_stat_time(data string, prefix string) ?u64 {
	microseconds := cpu_stat_counter(data, prefix)?
	if microseconds > max_u64 / 1000 { return none }
	return microseconds * 1000
}

fn cpu_stat_counter(data string, prefix string) ?u64 {
	if data.len == 0 || data[data.len - 1] != `\n` { return none }
	return control_number(data, prefix)
}
