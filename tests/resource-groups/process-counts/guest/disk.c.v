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

fn transfer_group_disk() ! {
	// Identify disposable backing files before entering the measured group.
	// VirtIO MMIO and SATA can enumerate their devices in different orders.
	write_control(hierarchy + '/cgroup.procs', '0', 0)!
	first_device := $if arm64 { '/dev/vda' } $else { '/dev/sd0' }
	second_device := $if arm64 { '/dev/vdb' } $else { '/dev/sd1' }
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
	read_id := u64(os.stat(read_device)!.rdev)
	write_control(leaf + '/io.max', '${C.major(read_id)}:${C.minor(read_id)} rbps=262144', 0)!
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

fn check_group_disk_io() ! {
	root := open_group(hierarchy)!
	defer { C.close(root) }
	workload := open_group(parent)!
	defer { C.close(workload) }
	descendant := open_group(leaf)!
	defer { C.close(descendant) }
	device := u64(os.stat(parent + counts_name)!.dev)
	mut data := [activitygroupio.disk_stat_read_limit]u8{}
	if activitygroupio.disk_io(root, device, true, &data[0], data.len) != none {
		return error('global root placeholder was presented as measured disk I/O')
	}
	idle := activitygroupio.disk_io(descendant, device, false, &data[0], data.len) or {
		return error('real idle group did not publish disk counters')
	}
	if idle != activitygroupio.DiskIo{} {
		return error('real idle group did not show measured zero bytes and operations')
	}
	pressure_before := group_pressure(descendant, device, &data[0])!
	pid := i32(C.fork())
	if pid == 0 {
		transfer_group_disk() or {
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
	source := sibling + '/io.stat'
	target := leaf + '/io.stat'
	if C.mount(&char(source.str), &char(target.str), unsafe { nil }, u64(C.MS_BIND), unsafe { nil }) != 0 {
		return error('bind disk counters: errno ${last_error()}')
	}
	defer { C.umount2(&char(target.str), 0) }
	if activitygroupio.disk_io(descendant, device, false, &data[0], data.len) != none {
		return error('accepted disk I/O through a same-device bind mount')
	}
	report('HWTEST GROUP DISK I/O PASS inclusive bytes and operations after exit, 2 devices, read=${child.read_bytes} write=${child.write_bytes} rios=${child.read_ops} wios=${child.write_ops}, same-device bind refused')
}
