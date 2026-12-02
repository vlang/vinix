// SPDX-License-Identifier: GPL-2.0-or-later
module main

import desktop.activitygroupio
import os

#include <fcntl.h>
#include <sys/mount.h>
#include <sys/sysmacros.h>
#include <unistd.h>

fn C.pwrite(i32, voidptr, usize, i64) isize
fn C.fsync(i32) i32
fn C.major(u64) u32
fn C.minor(u64) u32

const group_disk_page = 4096
const group_disk_offset = 16 * 1024 * 1024
const group_disk_marker = 'VINIX-GROUP-DISK-IO'
const group_disk_read_id = 'VINIX-CGROUP-R'
const group_disk_write_id = 'VINIX-CGROUP-W'

fn is_group_read_disk(fd i32) !bool {
	mut header := [group_disk_page]u8{}
	if C.pread(fd, unsafe { &header[0] }, header.len, 0) != header.len {
		return error('could not read fixture disk identity: errno ${last_error()}')
	}
	return match unsafe { tos(&header[0], group_disk_read_id.len) } {
		group_disk_read_id { true }
		group_disk_write_id { false }
		else { error('unrecognized fixture disk identity') }
	}
}

fn group_disk_id(path string) !string {
	device := u64(os.stat(path)!.rdev)
	return '${C.major(device)}:${C.minor(device)}'
}

fn transfer_group_disk(first_device string, second_device string) ! {
	// Identify disposable backing files before entering the measured group.
	// VirtIO MMIO and SATA can enumerate their devices in different orders.
	write_control(hierarchy + '/cgroup.procs', '0', 0)!
	first := open_read(first_device)!
	defer { C.close(first) }
	second := open_read(second_device)!
	defer { C.close(second) }
	read_first := is_group_read_disk(first)!
	if read_first == is_group_read_disk(second)! {
		return error('fixture disks do not have distinct roles')
	}
	reader := if read_first { first } else { second }
	read_device := if read_first { first_device } else { second_device }
	write_device := if read_first { second_device } else { first_device }
	read_id := group_disk_id(read_device)!
	write_control(leaf + '/io.max', '${read_id} rbps=262144 riops=1024', 0)!
	write_control(leaf + '/cgroup.procs', '0', 0)!
	writer := C.open(&char(write_device.str), C.O_RDWR | C.O_CLOEXEC, 0)
	if writer < 0 { return error('open ${write_device}: errno ${last_error()}') }
	defer { C.close(writer) }
	mut data := [group_disk_page]u8{}
	if C.pread(reader, unsafe { &data[0] }, data.len, group_disk_offset) != data.len || data[0] != 0 {
		return error('fixture disk read failed: errno ${last_error()}')
	}
	for index, byte in group_disk_marker {
		data[index] = byte
	}
	if C.pwrite(writer, unsafe { &data[0] }, data.len, group_disk_offset) != data.len
		|| C.fsync(writer) != 0 {
		return error('fixture disk write failed: errno ${last_error()}')
	}
}

fn expect_disk_limits(directory i32, device u64, data &u8, capacity int, expected activitygroupio.DiskLimits) ! {
	limits := activitygroupio.disk_limits(directory, device, data, capacity) or {
		return error('verified disk limits are unavailable')
	}
	if limits != expected { return error('read disk limits ${limits}, expected ${expected}') }
}

fn check_group_disk_io() ! {
	root := open_group(hierarchy)!
	defer { C.close(root) }
	workload := open_group(parent)!
	defer { C.close(workload) }
	descendant := open_group(leaf)!
	defer { C.close(descendant) }
	device := u64(os.stat(parent + counts_name)!.dev)
	mut data := [activitygroupio.disk_stat_read_limit]u8{}
	if activitygroupio.disk_io(root, device, true, &data[0], data.len) != none
		|| activitygroupio.disk_limits(root, device, &data[0], data.len) != none {
		return error('global root unexpectedly showed disk usage or limits')
	}
	idle := activitygroupio.disk_io(descendant, device, false, &data[0], data.len) or {
		return error('real idle group did not publish disk counters')
	}
	if idle != activitygroupio.DiskIo{} {
		return error('real idle group did not show measured zero bytes and operations')
	}
	expect_disk_limits(descendant, device, &data[0], data.len, activitygroupio.DiskLimits{})!
	first_device := $if arm64 { '/dev/vda' } $else { '/dev/sd0' }
	second_device := $if arm64 { '/dev/vdb' } $else { '/dev/sd1' }
	first_id := group_disk_id(first_device)!
	second_id := group_disk_id(second_device)!
	write_control(leaf + '/io.max', '${first_id} wbps=262144', 0)!
	expect_disk_limits(descendant, device, &data[0], data.len, activitygroupio.DiskLimits{1, true, false})!
	write_control(leaf + '/io.max', '${first_id} wbps=max', 0)!
	pressure_before := group_pressure(descendant, device, &data[0])!
	pid := i32(C.fork())
	if pid == 0 {
		transfer_group_disk(first_device, second_device) or {
			report('disk worker: ${err}')
			C._exit(1)
		}
		C._exit(0)
	}
	reap(pid, 0)!
	expect_counts(leaf, 0, 0)!
	child := activitygroupio.disk_io(descendant, device, false, &data[0], data.len) or {
		return error('exited descendant lost its disk totals')
	}
	ancestor := activitygroupio.disk_io(workload, device, false, &data[0], data.len) or {
		return error('ancestor lost the disk totals of its exited descendant')
	}
	if child.read_bytes != group_disk_page || child.write_bytes != group_disk_page
		|| child.read_ops != 1 || child.write_ops != 1 || ancestor != child {
		return error('unexpected disk I/O totals: ancestor ${ancestor}, descendant ${child}')
	}
	pressure_after := group_pressure(descendant, device, &data[0])!
	if pressure_after.io_throttles <= pressure_before.io_throttles {
		return error('group pressure did not record disk quota throttling')
	}
	report('HWTEST CASE group pressure reported disk throttle events ${pressure_before.io_throttles} -> ${pressure_after.io_throttles} PASS')
	raw := os.read_file(leaf + '/io.stat')!
	if raw.split_into_lines().len != 2 {
		return error('the descendant did not accrue I/O on both disks: ${raw}')
	}
	expect_disk_limits(descendant, device, &data[0], data.len, activitygroupio.DiskLimits{1, true, true})!
	expect_disk_limits(workload, device, &data[0], data.len, activitygroupio.DiskLimits{})!
	// The worker's read limit can be on either device. Set both rows explicitly.
	write_control(leaf + '/io.max', '${first_id} rbps=max wbps=262144 riops=max wiops=max', 0)!
	write_control(leaf + '/io.max', '${second_id} rbps=max wbps=max riops=max wiops=1024', 0)!
	both_rates := activitygroupio.DiskLimits{2, true, true}
	expect_disk_limits(descendant, device, &data[0], data.len, both_rates)!
	for name in ['io.stat', 'io.max']! {
		source := sibling + '/' + name
		target := leaf + '/' + name
		if C.mount(&char(source.str), &char(target.str), unsafe { nil }, u64(C.MS_BIND), unsafe { nil }) != 0 {
			return error('bind ${name}: errno ${last_error()}')
		}
		// Exercise the namespace-root safeguards on this real group too.
		io := activitygroupio.disk_io(descendant, device, true, &data[0], data.len)
		limits := activitygroupio.disk_limits(descendant, device, &data[0], data.len)
		if C.umount2(&char(target.str), 0) != 0 {
			return error('unmount ${name}: errno ${last_error()}')
		}
		if name == 'io.stat' && (io != none || limits != ?activitygroupio.DiskLimits(both_rates)) {
			return error('accepted substituted disk usage or lost verified disk limits')
		}
		if name == 'io.max' && (io != ?activitygroupio.DiskIo(child) || limits != none) {
			return error('accepted substituted disk limits or lost verified disk usage')
		}
	}
	write_control(parent + '/io.max', '${first_id} riops=1024', 0)!
	write_control(leaf + '/io.max', '${first_id} rbps=max wbps=max riops=max wiops=max', 0)!
	operation_rate := activitygroupio.DiskLimits{1, false, true}
	expect_disk_limits(descendant, device, &data[0], data.len, operation_rate)!
	write_control(leaf + '/io.max', '${second_id} rbps=max wbps=max riops=max wiops=max', 0)!
	expect_disk_limits(descendant, device, &data[0], data.len, activitygroupio.DiskLimits{})!
	expect_disk_limits(workload, device, &data[0], data.len, operation_rate)!
	remaining := activitygroupio.disk_io(descendant, device, false, &data[0], data.len) or {
		return error('clearing limits hid the disk totals')
	}
	if remaining != child { return error('clearing disk limits changed its cumulative totals') }
	report('HWTEST CASE verified local disk limit devices 0 -> 1 -> 2 -> 1 -> 0, independent usage and same-device bind refusal PASS')
	report('HWTEST CASE verified local byte rates, operation rates, both and no disk limits PASS')
	report('HWTEST GROUP DISK I/O PASS inclusive bytes and operations after exit, 2 devices, read=${child.read_bytes} write=${child.write_bytes} rios=${child.read_ops} wios=${child.write_ops}, same-device bind refused')
}
