// SPDX-License-Identifier: GPL-2.0-or-later
module main

import desktop.activitygroupio
import os
import time

#include <errno.h>
#include <fcntl.h>
#include <pthread.h>
#include <sched.h>
#include <signal.h>
#include <sys/mman.h>
#include <sys/mount.h>
#include <sys/reboot.h>
#include <sys/wait.h>
#include <unistd.h>

@[typedef]
struct C.pthread_t {}

@[typedef]
struct C.siginfo_t {}

fn C.__errno_location() &i32
fn C._exit(i32)
fn C.kill(i32, i32) i32
fn C.madvise(voidptr, usize, i32) i32
fn C.memcmp(voidptr, voidptr, usize) i32
fn C.mmap(voidptr, usize, i32, i32, i32, i64) voidptr
fn C.mount(&char, &char, &char, u64, voidptr) i32
fn C.pause() i32
fn C.pread(i32, voidptr, usize, i64) isize
fn C.pthread_create(&C.pthread_t, voidptr, fn (voidptr) voidptr, voidptr) i32
fn C.pthread_join(C.pthread_t, voidptr) i32
fn C.reboot(i32) i32
fn C.setgid(u32) i32
fn C.setuid(u32) i32
fn C.sleep(u32) u32
fn C.umount2(&char, i32) i32
fn C.unshare(i32) i32
fn C.usleep(u32) i32
fn C.waitid(i32, u32, &C.siginfo_t, i32) i32
fn C.waitpid(i32, &i32, i32) i32

const serial_device = $if arm64 { c'/dev/console' } $else { c'/dev/com1' }
const hierarchy = '/tmp/process-counts'
const parent = hierarchy + '/workload'
const branch = parent + '/branch'
const leaf = branch + '/leaf'
const sibling = parent + '/sibling'
const blocked = parent + '/blocked'
const counts_name = '/cgroup.vinix.processes'
const memory_workload = 4 * 1024 * 1024
const swap_workload = 256 * 1024

fn report(line string) {
	fd := C.open(serial_device, C.O_WRONLY | C.O_CLOEXEC, 0)
	text := line + '\n'
	C.write(if fd >= 0 { fd } else { 1 }, text.str, u32(text.len))
	if fd >= 0 { C.close(fd) }
}

fn last_error() i32 {
	return unsafe { *C.__errno_location() }
}

fn open_read(path string) !i32 {
	fd := C.open(&char(path.str), C.O_RDONLY | C.O_CLOEXEC, 0)
	if fd < 0 { return error('open ${path}: errno ${last_error()}') }
	return fd
}

fn read_at(fd i32, offset i64, limit int) !string {
	mut data := [4096]u8{}
	size := C.pread(fd, unsafe { &data[0] }, usize(limit), offset)
	if size < 0 || size >= data.len {
		return error('pread at ${offset}: ${size}, errno ${last_error()}')
	}
	return unsafe { tos_clone(&data[0]) }
}

fn expect_counts(group string, direct int, subtree int) ! {
	fd := open_read(group + counts_name)!
	defer { C.close(fd) }
	expect_at(fd, direct, subtree) or { return error('${group}: ${err}') }
}

fn expect_at(fd i32, direct int, subtree int) ! {
	wanted := 'direct ${direct}\nsubtree ${subtree}\n'
	got := read_at(fd, 0, 64)!
	if got != wanted { return error('wanted ${wanted.trim_space()}, got ${got.trim_space()}') }
}

fn check_identity(process string, group string, shown string) ! {
	info := os.stat(group + counts_name)!
	mut accounting_id := ''
	for line in os.read_file(process + '/status')!.split_into_lines() {
		if line.starts_with('VinixAccountingId:\t') {
			accounting_id = line.all_after_first('\t')
			break
		}
	}
	if accounting_id.u64() == 0 { return error('missing process accounting ID') }
	wanted := '${accounting_id} ${info.dev} ${info.inode}\n0::${shown}\n'
	got := os.read_file(process + '/cgroup_identity')!
	if got != wanted { return error('wanted identity ${wanted}, got ${got}') }
}

fn write_control(path string, value string, wanted_error i32) ! {
	fd := C.open(&char(path.str), C.O_WRONLY | C.O_CLOEXEC, 0)
	if fd < 0 { return error('write open ${path}: errno ${last_error()}') }
	defer { C.close(fd) }
	n := C.write(fd, value.str, u32(value.len))
	if (wanted_error == 0 && n != value.len) || (wanted_error != 0 && (n != -1 || last_error() != wanted_error)) {
		return error('write ${path}: ${n}, errno ${last_error()}, expected errno ${wanted_error}')
	}
}

fn reap(pid i32, expected i32) ! {
	mut status := i32(0)
	if pid < 0 || C.waitpid(pid, &status, 0) != pid || status != expected {
		return error('wait ${pid}: status ${status}, expected ${expected}')
	}
}

fn open_group(path string) !i32 {
	fd := activitygroupio.open_directory(path)
	if fd < 0 { return error('open group ${path}: errno ${last_error()}') }
	return fd
}

fn expect_descendant_groups(directory i32, device u64, buffer &u8, expected u64) ! {
	count := activitygroupio.descendant_groups(directory, device, buffer) or {
		return error('could not read verified group topology')
	}
	if count != expected { return error('descendant groups ${count}, expected ${expected}') }
}

fn check_group_descendants() ! {
	root := open_group(hierarchy)!
	defer { C.close(root) }
	ancestor := open_group(parent)!
	defer { C.close(ancestor) }
	descendant := open_group(leaf)!
	defer { C.close(descendant) }
	device := u64(os.stat(parent + counts_name)!.dev)
	mut data := [256]u8{}
	root_count := activitygroupio.descendant_groups(root, device, &data[0]) or {
		return error('global root omitted its descendant group count')
	}
	expect_descendant_groups(ancestor, device, &data[0], 4)!
	expect_descendant_groups(descendant, device, &data[0], 0)!
	new_group := leaf + '/empty'
	os.mkdir(new_group)!
	expect_counts(new_group, 0, 0)!
	expect_descendant_groups(root, device, &data[0], root_count + 1)!
	expect_descendant_groups(ancestor, device, &data[0], 5)!
	expect_descendant_groups(descendant, device, &data[0], 1)!
	os.rmdir(new_group)!
	expect_descendant_groups(root, device, &data[0], root_count)!
	expect_descendant_groups(ancestor, device, &data[0], 4)!
	expect_descendant_groups(descendant, device, &data[0], 0)!
	source := parent + '/cgroup.stat'
	target := leaf + '/cgroup.stat'
	if C.mount(&char(source.str), &char(target.str), unsafe { nil }, u64(C.MS_BIND), unsafe { nil }) != 0 {
		return error('bind cgroup.stat: errno ${last_error()}')
	}
	mounted := activitygroupio.descendant_groups(descendant, device, &data[0])
	if C.umount2(&char(target.str), 0) != 0 {
		return error('unmount cgroup.stat: errno ${last_error()}')
	}
	if mounted != none { return error('accepted a same-device substitute for cgroup.stat') }
	expect_descendant_groups(descendant, device, &data[0], 0)!
	report('HWTEST CASE verified descendant groups through creation, removal and same-device bind refusal PASS')
}

fn expect_topology_limits(directory i32, device u64, buffer &u8, descendants u64, depth u64) ! {
	limits := activitygroupio.topology_limits(directory, device, buffer)
	if limits.max_descendants != ?u64(descendants) || limits.max_depth != ?u64(depth) {
		return error('group topology limits ${limits}, expected descendants ${descendants} and depth ${depth}')
	}
}

fn expect_group_creation_denied(path string) ! {
	if C.mkdir(&char(path.str), 0o755) != -1 || last_error() != C.ENOSPC {
		return error('creating ${path} did not fail with ENOSPC')
	}
}

fn check_group_topology_limits() ! {
	root := open_group(hierarchy)!
	defer { C.close(root) }
	ancestor := open_group(parent)!
	defer { C.close(ancestor) }
	descendant := open_group(leaf)!
	defer { C.close(descendant) }
	device := u64(os.stat(parent + counts_name)!.dev)
	mut data := [32]u8{}
	expect_topology_limits(root, device, &data[0], max_u64, max_u64)!
	expect_topology_limits(ancestor, device, &data[0], max_u64, max_u64)!
	expect_topology_limits(descendant, device, &data[0], max_u64, max_u64)!
	candidate := leaf + '/limited'
	leaf_descendants := leaf + '/cgroup.max.descendants'
	leaf_depth := leaf + '/cgroup.max.depth'
	parent_descendants := parent + '/cgroup.max.descendants'
	parent_depth := parent + '/cgroup.max.depth'
	write_control(leaf_descendants, '0', 0)!
	expect_topology_limits(descendant, device, &data[0], 0, max_u64)!
	expect_group_creation_denied(candidate)!
	write_control(leaf_descendants, 'max', 0)!
	write_control(leaf_depth, '0', 0)!
	expect_topology_limits(descendant, device, &data[0], max_u64, 0)!
	expect_group_creation_denied(candidate)!
	write_control(leaf_depth, 'max', 0)!
	write_control(parent_descendants, '4', 0)!
	expect_topology_limits(ancestor, device, &data[0], 4, max_u64)!
	expect_topology_limits(descendant, device, &data[0], max_u64, max_u64)!
	expect_group_creation_denied(candidate)!
	write_control(parent_descendants, '5', 0)!
	os.mkdir(candidate)!
	os.rmdir(candidate)!
	write_control(parent_depth, '2', 0)!
	expect_topology_limits(ancestor, device, &data[0], 5, 2)!
	expect_group_creation_denied(candidate)!
	write_control(parent_depth, '3', 0)!
	os.mkdir(candidate)!
	os.rmdir(candidate)!
	for file in ['cgroup.max.descendants', 'cgroup.max.depth']! {
		source := parent + '/' + file
		target := leaf + '/' + file
		if C.mount(&char(source.str), &char(target.str), unsafe { nil }, u64(C.MS_BIND), unsafe { nil }) != 0 {
			return error('bind ${file}: errno ${last_error()}')
		}
		mounted := activitygroupio.topology_limits(descendant, device, &data[0])
		if C.umount2(&char(target.str), 0) != 0 { return error('unmount ${file}: errno ${last_error()}') }
		expected := if file == 'cgroup.max.depth' {
			activitygroupio.TopologyLimits{ max_descendants: u64(max_u64) }
		} else {
			activitygroupio.TopologyLimits{ max_depth: u64(max_u64) }
		}
		if mounted != expected { return error('mounted topology limit replaced its verified group value') }
	}
	expect_topology_limits(descendant, device, &data[0], max_u64, max_u64)!
	write_control(parent_descendants, 'max', 0)!
	write_control(parent_depth, 'max', 0)!
	report('HWTEST CASE verified zero, finite and unlimited topology limits, with enforcement and bind refusal PASS')
}

fn expect_local_freeze(directory i32, device u64, buffer &u8, expected bool) ! {
	local := activitygroupio.local_freeze(directory, device, buffer) or {
		return error('could not read the verified local freezer setting')
	}
	if local != expected { return error('local freeze ${local}, expected ${expected}') }
}

fn check_group_local_freeze() ! {
	ancestor := open_group(parent)!
	defer { C.close(ancestor) }
	descendant := open_group(leaf)!
	defer { C.close(descendant) }
	device := u64(os.stat(parent + counts_name)!.dev)
	mut data := [3]u8{}
	source := parent + '/cgroup.freeze'
	target := leaf + '/cgroup.freeze'
	expect_local_freeze(ancestor, device, &data[0], false)!
	expect_local_freeze(descendant, device, &data[0], false)!
	write_control(source, '1', 0)!
	expect_local_freeze(ancestor, device, &data[0], true)!
	expect_local_freeze(descendant, device, &data[0], false)!
	if !os.read_file(leaf + '/cgroup.events')!.contains('\nfrozen 1\n') {
		return error('the descendant did not inherit the effective freeze')
	}
	if C.mount(&char(source.str), &char(target.str), unsafe { nil }, u64(C.MS_BIND), unsafe { nil }) != 0 {
		return error('bind cgroup.freeze: errno ${last_error()}')
	}
	mounted := activitygroupio.local_freeze(descendant, device, &data[0])
	if C.umount2(&char(target.str), 0) != 0 {
		return error('unmount cgroup.freeze: errno ${last_error()}')
	}
	if mounted != none { return error('accepted a same-device substitute for cgroup.freeze') }
	write_control(target, '1', 0)!
	write_control(source, '0', 0)!
	expect_local_freeze(ancestor, device, &data[0], false)!
	expect_local_freeze(descendant, device, &data[0], true)!
	write_control(target, '0', 0)!
	expect_local_freeze(descendant, device, &data[0], false)!
	report('HWTEST CASE verified local freeze, inherited freeze and same-device bind refusal PASS')
}

fn group_pressure(directory i32, device u64, buffer &u8) !activitygroupio.PressureSummary {
	snapshot := activitygroupio.pressure_snapshot(directory, device, buffer) or {
		return error('could not read verified group pressure')
	}
	return snapshot.summary or { error('incomplete group pressure snapshot') }
}

struct MemoryControlCheck {
	high_bytes u64
	max_bytes u64
	high_events u64
	max_events u64
}

fn group_memory_controls(directory i32, device u64, buffer &u8) !MemoryControlCheck {
	snapshot := activitygroupio.pressure_snapshot(directory, device, buffer) or {
		return error('could not read verified group memory controls')
	}
	return MemoryControlCheck{
		high_bytes: snapshot.memory.high_bytes or { return error('missing memory.high threshold') }
		max_bytes: snapshot.memory.max_bytes or { return error('missing memory.max limit') }
		high_events: snapshot.memory.high_events or { return error('missing memory.high events') }
		max_events: snapshot.memory.max_events or { return error('missing memory.max events') }
	}
}

fn check_group_cpu_split(before activitygroupio.CpuTimes, after activitygroupio.CpuTimes) !(u64, u64) {
	user_before := before.user_ns or { return error('group has no initial user CPU time') }
	system_before := before.system_ns or { return error('group has no initial system CPU time') }
	user_after := after.user_ns or { return error('group lost measured user CPU time after exit') }
	system_after := after.system_ns or { return error('group lost measured system CPU time after exit') }
	if user_after <= user_before || system_after <= system_before {
		return error('CPU time did not grow in both modes: user ${user_before} -> ${user_after}, system ${system_before} -> ${system_after}')
	}
	total := after.usage_ns or { return error('group has no measured total CPU time') }
	// cpu.stat floors the total and each component to microseconds separately.
	if user_after + system_after > total || total - (user_after + system_after) > 1000 {
		return error('split CPU time did not match the group total')
	}
	return user_after - user_before, system_after - system_before
}

fn check_group_cpu() ! {
	ancestor := open_group(hierarchy)!
	defer { C.close(ancestor) }
	workload := open_group(parent)!
	defer { C.close(workload) }
	descendant := open_group(leaf)!
	defer { C.close(descendant) }
	device := u64(os.stat(parent + counts_name)!.dev)
	mut data := [768]u8{}
	if activitygroupio.cpu_times(ancestor, device, true, &data[0]) != activitygroupio.CpuTimes{} {
		return error('global root placeholder was shown as measured CPU time')
	}
	if activitygroupio.cpu_limit(ancestor, device, &data[0]) != none {
		return error('global root exposed a configured CPU quota')
	}
	initial_parent_cpu := activitygroupio.cpu_times(workload, device, false, &data[0])
	parent_before := initial_parent_cpu.usage_ns or {
		return error('workload has no measured CPU time')
	}
	initial_cpu := activitygroupio.cpu_times(descendant, device, false, &data[0])
	leaf_before := initial_cpu.usage_ns or {
		return error('descendant has no measured CPU time')
	}
	throttled_before := initial_cpu.throttled_ns or { return error('descendant has no throttle duration') }
	periods_before := initial_cpu.periods_elapsed or { return error('descendant has no elapsed CPU period count') }
	before := group_pressure(descendant, device, &data[0])!
	write_control(leaf + '/cpu.max', '1000 100000', 0)!
	defer { write_control(leaf + '/cpu.max', 'max 100000', 0) or {} }
	finite := activitygroupio.cpu_limit(descendant, device, &data[0]) or {
		return error('descendant has no verified CPU quota')
	}
	if finite.quota_us != ?u64(1000) || finite.period_us != 100000 {
		return error('unexpected finite CPU quota or period')
	}
	pid := i32(C.fork())
	if pid == 0 {
		write_control(leaf + '/cgroup.procs', '0', 0) or { C._exit(1) }
		deadline := time.sys_mono_now() + 550 * time.millisecond
		for time.sys_mono_now() < deadline {
			for _ in 0 .. 1000 { C.getppid() }
		}
		C._exit(0)
	}
	reap(pid, 0)!
	expect_counts(leaf, 0, 0)!
	final_cpu := activitygroupio.cpu_times(descendant, device, false, &data[0])
	leaf_after := final_cpu.usage_ns or {
		return error('descendant lost measured CPU time after exit')
	}
	throttled_after := final_cpu.throttled_ns or { return error('descendant lost throttle duration after exit') }
	periods_after := final_cpu.periods_elapsed or { return error('descendant lost its elapsed CPU period count after exit') }
	if periods_after <= periods_before {
		return error('CPU periods did not advance during the workload: ${periods_before} -> ${periods_after}')
	}
	final_parent_cpu := activitygroupio.cpu_times(workload, device, false, &data[0])
	parent_after := final_parent_cpu.usage_ns or {
		return error('workload lost measured CPU time after exit')
	}
	parent_periods_before := initial_parent_cpu.periods_elapsed or { return error('ancestor has no elapsed CPU period count') }
	parent_periods_after := final_parent_cpu.periods_elapsed or { return error('ancestor lost its elapsed CPU period count') }
	if parent_periods_after <= parent_periods_before {
		return error('CPU periods did not advance in the unlimited ancestor: ${parent_periods_before} -> ${parent_periods_after}')
	}
	if leaf_after <= leaf_before || parent_after < parent_before
		|| parent_after - parent_before < leaf_after - leaf_before {
		return error('unexpected inclusive CPU time: parent ${parent_before} -> ${parent_after}, leaf ${leaf_before} -> ${leaf_after}')
	}
	leaf_user, leaf_system := check_group_cpu_split(initial_cpu, final_cpu)!
	parent_user, parent_system := check_group_cpu_split(initial_parent_cpu, final_parent_cpu)!
	if parent_user + 1000 < leaf_user || parent_system + 1000 < leaf_system {
		return error('ancestor has less CPU activity than its descendant in at least one mode')
	}
	report('HWTEST CASE verified split CPU time after exit: leaf ${leaf_user} user / ${leaf_system} system ns, ancestor ${parent_user} user / ${parent_system} system ns PASS')
	after := group_pressure(descendant, device, &data[0])!
	if after.cpu_throttles <= before.cpu_throttles {
		return error('group pressure did not record CPU quota throttling')
	}
	report('HWTEST CASE group pressure reported CPU throttle events ${before.cpu_throttles} -> ${after.cpu_throttles} PASS')
	if throttled_before != 0 || throttled_after <= throttled_before
		|| throttled_after > (after.cpu_throttles - before.cpu_throttles) * u64(100 * time.millisecond) {
		return error('invalid scheduled CPU throttle duration: ${throttled_before} -> ${throttled_after} ns')
	}
	report('HWTEST CASE verified scheduled CPU throttle time ${throttled_before} -> ${throttled_after} ns PASS')
	write_control(leaf + '/cpu.max', 'max 250000', 0)!
	unlimited := activitygroupio.cpu_limit(descendant, device, &data[0]) or {
		return error('unlimited CPU setting became unreadable')
	}
	if unlimited.quota_us != none || unlimited.period_us != 250000 {
		return error('unlimited CPU setting lost its configured period')
	}
	if activitygroupio.cpu_times(descendant, device, false, &data[0]).periods_elapsed != ?u64(periods_after) {
		return error('reconfiguring the idle group reset its elapsed CPU period count')
	}
	report('HWTEST CASE verified elapsed CPU periods ${periods_before} -> ${periods_after} in the leaf and ${parent_periods_before} -> ${parent_periods_after} in the unlimited ancestor, retained after exit and reconfiguration PASS')
	limit_source := sibling + '/cpu.max'
	limit_target := leaf + '/cpu.max'
	if C.mount(&char(limit_source.str), &char(limit_target.str), unsafe { nil }, u64(C.MS_BIND), unsafe { nil }) != 0 {
		return error('bind a sibling CPU quota over the target: errno ${last_error()}')
	}
	verified := activitygroupio.cpu_limit(descendant, device, &data[0])
	if C.umount2(&char(limit_target.str), 0) != 0 { return error('unmount the substitute CPU quota') }
	if verified != none || activitygroupio.cpu_times(descendant, device, false, &data[0]).throttled_ns == none {
		return error('CPU quota reader accepted a substitute or lost independent throttle data')
	}
	report('HWTEST CASE verified finite and unlimited CPU quotas, periods and same-device bind refusal PASS')
	verified_count := activitygroupio.open_control(descendant, c'cgroup.vinix.processes')
	if verified_count < 0 { return error('verified count path failed: errno ${last_error()}') }
	C.close(verified_count)
	source := sibling + '/cpu.stat'
	target := leaf + '/cpu.stat'
	if C.mount(&char(source.str), &char(target.str), unsafe { nil }, u64(C.MS_BIND), unsafe { nil }) != 0 {
		return error('bind a sibling CPU control over the target: errno ${last_error()}')
	}
	defer { C.umount2(&char(target.str), 0) }
	overlay := activitygroupio.open_control(descendant, c'cpu.stat')
	if overlay >= 0 {
		C.close(overlay)
		return error('accepted CPU data through a same-device bind mount')
	}
	if last_error() != C.EXDEV
		|| activitygroupio.cpu_times(descendant, device, false, &data[0]) != activitygroupio.CpuTimes{} {
		return error('did not reject the substitute CPU control')
	}
	report('HWTEST CASE inclusive CPU time after exit and same-device bind refusal PASS')
}

fn hold_group_memory(group string, ready i32) ! {
	write_control(group + '/cgroup.procs', '0', 0)!
	region := C.mmap(unsafe { nil }, memory_workload, C.PROT_READ | C.PROT_WRITE,
		C.MAP_PRIVATE | C.MAP_ANONYMOUS, -1, 0)
	if region == voidptr(-1) { return error('mmap: errno ${last_error()}') }
	unsafe { C.memset(region, 0xa5, memory_workload) }
	if C.write(ready, region, 1) != 1 { return error('could not report the committed mapping') }
	C.close(ready)
	for { C.pause() }
}

fn fork_group_memory(group string, read_fd i32, ready_fd i32) !i32 {
	pid := i32(C.fork())
	if pid < 0 { return error('could not start the memory worker') }
	if pid == 0 {
		C.close(read_fd)
		hold_group_memory(group, ready_fd) or { report('memory worker: ${err}'); C._exit(1) }
		C._exit(1)
	}
	return pid
}

fn await_memory_charge(directory i32, device u64, minimum u64, maximum u64, buffer &u8) !(u64, u64) {
	mut charge := u64(0)
	for _ in 0 .. 50 {
		snapshot := activitygroupio.pressure_snapshot(directory, device, buffer) or {
			return error('missing charged memory snapshot')
		}
		charge = snapshot.memory_bytes or { return error('missing current memory charge') }
		peak := snapshot.memory_peak_bytes or { return error('missing peak memory charge') }
		if peak < charge { return error('peak memory charge is below the same snapshot\'s current charge') }
		if charge >= minimum && charge <= maximum { return charge, peak }
		C.usleep(100000)
	}
	return error('charged memory ${charge} did not reach ${minimum}–${maximum}')
}

fn expect_memory_oom_events(directory i32, device u64, buffer &u8, events u64, targets u64) ! {
	snapshot := activitygroupio.memory_oom_events(directory, device, buffer)
	if snapshot.events != ?u64(events) || snapshot.kill_targets != ?u64(targets) {
		return error('verified OOM counters ${snapshot}; expected ${events} events and ${targets} targets')
	}
}

fn expect_memory_oom_policy(directory i32, device u64, buffer &u8,
	expected activitygroupio.MemoryOomPolicy) ! {
	policy := activitygroupio.memory_oom_policy(directory, device, buffer) or {
		return error('OOM policy is unavailable')
	}
	if policy != expected { return error('read OOM policy ${policy}, expected ${expected}') }
}

fn check_group_memory() ! {
	root := open_group(hierarchy)!
	defer { C.close(root) }
	ancestor := open_group(parent)!
	defer { C.close(ancestor) }
	descendant := open_group(leaf)!
	defer { C.close(descendant) }
	device := u64(os.stat(parent + counts_name)!.dev)
	mut data := [768]u8{}
	if activitygroupio.pressure_snapshot(root, device, &data[0]) != none {
		return error('global root unexpectedly has a group pressure snapshot')
	}
	if activitygroupio.memory_oom_events(root, device, &data[0]) != activitygroupio.MemoryOomEvents{} {
		return error('global root unexpectedly has OOM counters')
	}
	if activitygroupio.memory_oom_policy(root, device, &data[0]) != none {
		return error('global root unexpectedly has OOM policy')
	}
	expect_memory_oom_policy(descendant, device, &data[0], .largest_process)!
	expect_memory_oom_events(descendant, device, &data[0], 0, 0)!
	parent_before, parent_peak_before := await_memory_charge(ancestor, device, 0, max_u64, &data[0])!
	leaf_before, leaf_peak_before := await_memory_charge(descendant, device, 0, max_u64, &data[0])!
	if group_pressure(descendant, device, &data[0])!.memory != .normal {
		return error('unlimited group did not show normal memory pressure')
	}
	cap := parent_before + 64 * 1024 * 1024
	high := leaf_before + memory_workload / 2
	write_control(parent + '/memory.max', cap.str(), 0)!
	write_control(leaf + '/memory.high', high.str(), 0)!
	initial := group_memory_controls(descendant, device, &data[0])!
	ancestor_start := group_memory_controls(ancestor, device, &data[0])!
	if ancestor_start.max_bytes != cap || initial.max_bytes != u64(max_u64)
		|| initial.high_bytes != high || ancestor_start.high_bytes != u64(max_u64) {
		return error('the memory controls did not report each group\'s own configured thresholds')
	}
	mut pipe := [2]i32{}
	if unsafe { C.pipe(&pipe[0]) } != 0 { return error('could not create memory worker pipe') }
	defer { C.close(pipe[0]) }
	pid := fork_group_memory(leaf, pipe[0], pipe[1]) or {
		C.close(pipe[1])
		return err
	}
	C.close(pipe[1])
	mut reaped := false
	defer {
		if !reaped { C.kill(pid, C.SIGKILL); reap(pid, C.SIGKILL) or {} }
	}
	mut ready := u8(0)
	if C.read(pipe[0], &ready, 1) != 1 || ready != 0xa5 {
		return error('memory worker did not commit its mapping')
	}
	leaf_active, leaf_peak_active := await_memory_charge(descendant, device, leaf_before + memory_workload, max_u64, &data[0])!
	parent_active, parent_peak_active := await_memory_charge(ancestor, device, parent_before + memory_workload, max_u64, &data[0])!
	if group_pressure(descendant, device, &data[0])!.memory != .warning {
		return error('memory charge above memory.high did not show warning pressure')
	}
	high_snapshot := group_memory_controls(descendant, device, &data[0])!
	if high_snapshot.high_events <= initial.high_events || high_snapshot.max_events != initial.max_events {
		return error('crossing memory.high did not increment the high counter alone')
	}
	write_control(leaf + '/memory.high', 'max', 0)!
	if group_pressure(descendant, device, &data[0])!.memory != .normal {
		return error('memory pressure did not return to normal after clearing memory.high')
	}
	report('HWTEST CASE group memory pressure normal, warning, normal PASS')
	write_control(leaf + '/memory.max', '1', 0)!
	mut status := i32(0)
	reaped = C.waitpid(pid, &status, 0) == pid
	if !reaped || status != C.SIGKILL { return error('memory.max did not stop the fixture worker') }
	expect_counts(leaf, 0, 0)!
	leaf_after, leaf_peak_after := await_memory_charge(descendant, device, 0, leaf_active - memory_workload, &data[0])!
	parent_after, parent_peak_after := await_memory_charge(ancestor, device, 0, parent_active - memory_workload, &data[0])!
	report('HWTEST CASE descendant charged memory ${leaf_before} -> ${leaf_active} -> ${leaf_after}, ancestor ${parent_before} -> ${parent_active} -> ${parent_after} PASS')
	if leaf_peak_active <= leaf_peak_before || parent_peak_active <= parent_peak_before
		|| leaf_peak_after < leaf_peak_active || parent_peak_after < parent_peak_active {
		return error('peak memory charge did not grow with the worker and survive its exit')
	}
	report('HWTEST CASE verified peak charged memory after exit: leaf ${leaf_peak_before} -> ${leaf_peak_active} -> ${leaf_peak_after}, ancestor ${parent_peak_before} -> ${parent_peak_active} -> ${parent_peak_after} PASS')
	limited := group_memory_controls(descendant, device, &data[0])!
	if limited.max_events <= initial.max_events || limited.max_bytes != u64(1) || limited.high_events != high_snapshot.high_events
		|| limited.high_bytes != u64(max_u64) || group_memory_controls(ancestor, device, &data[0])!.max_events != ancestor_start.max_events {
		return error('lowering memory.max did not preserve the high counter and isolate limit events to the leaf')
	}
	write_control(leaf + '/memory.max', 'max', 0)!
	write_control(parent + '/memory.max', 'max', 0)!
	reset := group_memory_controls(descendant, device, &data[0])!
	if reset.max_bytes != u64(max_u64) || reset.max_events != limited.max_events {
		return error('clearing memory.max lost the cumulative limit events')
	}
	report('HWTEST CASE verified configured memory limits and pressure events PASS')
	expect_memory_oom_events(descendant, device, &data[0], 1, 1)!
	expect_memory_oom_events(ancestor, device, &data[0], 0, 0)!
	expect_memory_oom_policy(descendant, device, &data[0], .largest_process)!
	report('HWTEST CASE verified OOM counters 0/0 -> 1/1 after one process exited and retained at its limiting group PASS')

	// The kernel has 128 shared subscription slots. Sequential snapshots
	// must release their descriptor and make its slot available again.
	for _ in 0 .. 129 {
		if activitygroupio.charged_memory_bytes(descendant, device, &data[0]) == none {
			return error('a closed pressure snapshot did not release its subscription slot')
		}
	}
	source := sibling + '/resource.pressure'
	target := leaf + '/resource.pressure'
	if C.mount(&char(source.str), &char(target.str), unsafe { nil }, C.MS_BIND, unsafe { nil }) != 0 {
		return error('bind pressure snapshot: errno ${last_error()}')
	}
	defer { C.umount2(&char(target.str), 0) }
	if activitygroupio.pressure_snapshot(descendant, device, &data[0]) != none {
		return error('accepted charged memory through a same-device bind mount')
	}
	report('HWTEST CASE charged memory subscription reuse and same-device bind refusal PASS')
}

fn check_group_oom_policy() ! {
	directory := open_group(sibling)!
	defer { C.close(directory) }
	device := u64(os.stat(sibling + counts_name)!.dev)
	mut data := [768]u8{}
	expect_memory_oom_events(directory, device, &data[0], 0, 0)!
	policy_file := sibling + '/memory.oom.group'
	expect_memory_oom_policy(directory, device, &data[0], .largest_process)!
	write_control(policy_file, '2', C.EINVAL)!
	expect_memory_oom_policy(directory, device, &data[0], .largest_process)!
	write_control(policy_file, '1', 0)!
	expect_memory_oom_policy(directory, device, &data[0], .whole_group)!
	mut pipe := [2]i32{}
	if unsafe { C.pipe(&pipe[0]) } != 0 { return error('could not create memory workers pipe') }
	defer { C.close(pipe[0]) }
	mut workers := [2]i32{}
	defer {
		for pid in workers {
			if pid <= 0 { continue }
			C.kill(pid, C.SIGKILL)
			reap(pid, C.SIGKILL) or {}
		}
	}
	for index in 0 .. workers.len {
		workers[index] = fork_group_memory(sibling, pipe[0], pipe[1]) or {
			C.close(pipe[1])
			return err
		}
	}
	C.close(pipe[1])
	for _ in 0 .. workers.len {
		mut ready := u8(0)
		if C.read(pipe[0], &ready, 1) != 1 || ready != 0xa5 {
			return error('memory worker did not commit its mapping for group OOM enforcement')
		}
	}
	expect_counts(sibling, 2, 2)!
	write_control(sibling + '/memory.max', '1', 0)!
	defer { write_control(sibling + '/memory.max', 'max', 0) or {} }
	for index in 0 .. workers.len {
		pid := workers[index]
		mut status := i32(0)
		if C.waitpid(pid, &status, 0) != pid { return error('could not reap group OOM target ${pid}') }
		workers[index] = 0
		if status != C.SIGKILL { return error('group OOM target ${pid} exited with status ${status}') }
	}
	expect_counts(sibling, 0, 0)!
	expect_memory_oom_events(directory, device, &data[0], 1, 2)!
	expect_memory_oom_policy(directory, device, &data[0], .whole_group)!
	report('HWTEST CASE verified one group OOM event selected two processes PASS')

	descendant := open_group(leaf)!
	defer { C.close(descendant) }
	for name in ['memory.events', 'memory.oom.group']! {
		source := sibling + '/' + name
		target := leaf + '/' + name
		if C.mount(&char(source.str), &char(target.str), unsafe { nil }, C.MS_BIND, unsafe { nil }) != 0 {
			return error('bind ${name}: errno ${last_error()}')
		}
		events := activitygroupio.memory_oom_events(descendant, device, &data[0])
		policy := activitygroupio.memory_oom_policy(descendant, device, &data[0])
		if C.umount2(&char(target.str), 0) != 0 {
			return error('unmount ${name}: errno ${last_error()}')
		}
		if (events == activitygroupio.MemoryOomEvents{}) != (name == 'memory.events')
			|| (policy == none) != (name == 'memory.oom.group') {
			return error('accepted a substituted OOM control or lost the verified sibling: ${name}')
		}
	}
	write_control(policy_file, '0', 0)!
	expect_memory_oom_policy(directory, device, &data[0], .largest_process)!
	expect_memory_oom_events(directory, device, &data[0], 1, 2)!
	report('HWTEST CASE verified OOM counters refuse a same-device bind PASS')
	report('HWTEST CASE verified OOM policy 0 -> 1 -> 0, independent counters and same-device bind refusal PASS')
}

fn pageout_group_memory(ancestor i32, descendant i32, device u64, data &u8, expected_charge u64) ! {
	write_control(leaf + '/cgroup.procs', '0', 0)!
	region := C.mmap(unsafe { nil }, swap_workload, C.PROT_READ | C.PROT_WRITE,
		C.MAP_PRIVATE | C.MAP_ANONYMOUS, -1, 0)
	if region == voidptr(-1) { return error('mmap for group pageout: errno ${last_error()}') }
	defer { C.munmap(region, swap_workload) }
	unsafe { C.memset(region, 0xa5, swap_workload) }
	if C.madvise(region, swap_workload, C.MADV_PAGEOUT) != 0 {
		return error('madvise for group pageout: errno ${last_error()}')
	}
	leaf_swap := activitygroupio.swap_snapshot(descendant, device, false, data)
	parent_swap := activitygroupio.swap_snapshot(ancestor, device, false, data)
	if leaf_swap.bytes != ?u64(expected_charge) || parent_swap.bytes != leaf_swap.bytes {
		return error('leaf or ancestor swap charge differs from ${expected_charge}: ${leaf_swap}, ${parent_swap}')
	}
}

fn run_group_pageout(ancestor i32, descendant i32, device u64, data &u8, expected_charge u64) ! {
	pid := i32(C.fork())
	if pid == 0 {
		pageout_group_memory(ancestor, descendant, device, data, expected_charge) or {
			report('swap worker: ${err}')
			C._exit(1)
		}
		C._exit(0)
	}
	reap(pid, 0)!
}

fn group_swap_denials(directory i32, device u64, data &u8) !u64 {
	snapshot := activitygroupio.pressure_snapshot(directory, device, data) or {
		return error('missing verified pressure snapshot for swap denials')
	}
	return snapshot.swap_limit_events or { error('missing swap limit denials') }
}

fn check_group_swap() ! {
	root := open_group(hierarchy)!
	defer { C.close(root) }
	ancestor := open_group(parent)!
	defer { C.close(ancestor) }
	descendant := open_group(leaf)!
	defer { C.close(descendant) }
	device := u64(os.stat(leaf + counts_name)!.dev)
	mut data := [768]u8{}
	if activitygroupio.swap_snapshot(root, device, true, &data[0]) != activitygroupio.SwapSnapshot{} {
		return error('global root exposed a group swap charge or limit')
	}
	if group_swap_denials(descendant, device, &data[0])! != 0
		|| group_swap_denials(ancestor, device, &data[0])! != 0 {
		return error('unused swap limits already reported denials')
	}
	write_control(leaf + '/memory.swap.max', '0', 0)!
	initial := activitygroupio.swap_snapshot(descendant, device, false, &data[0])
	if initial.bytes != ?u64(0) || initial.max_bytes != ?u64(0) {
		return error('zero swap usage and limit did not read back')
	}
	run_group_pageout(ancestor, descendant, device, &data[0], 0)!
	leaf_denials := group_swap_denials(descendant, device, &data[0])!
	if leaf_denials == 0 || group_swap_denials(ancestor, device, &data[0])! != 0 {
		return error('leaf swap quota did not record its own denials')
	}
	write_control(leaf + '/memory.swap.max', (swap_workload * 2).str(), 0)!
	write_control(parent + '/memory.swap.max', '0', 0)!
	run_group_pageout(ancestor, descendant, device, &data[0], 0)!
	ancestor_denials := group_swap_denials(ancestor, device, &data[0])!
	if ancestor_denials == 0 || group_swap_denials(descendant, device, &data[0])! != leaf_denials {
		return error('ancestor swap quota did not record denials separately from its leaf')
	}
	write_control(parent + '/memory.swap.max', 'max', 0)!
	if activitygroupio.swap_snapshot(descendant, device, false, &data[0]).max_bytes != ?u64(swap_workload * 2)
		|| activitygroupio.swap_snapshot(ancestor, device, false, &data[0]).max_bytes != ?u64(max_u64) {
		return error('finite leaf or unlimited ancestor swap limit did not read back')
	}
	run_group_pageout(ancestor, descendant, device, &data[0], swap_workload)!
	write_control(leaf + '/memory.swap.max', 'max', 0)!
	final := activitygroupio.swap_snapshot(descendant, device, false, &data[0])
	if final.bytes != ?u64(0) || final.max_bytes != ?u64(max_u64)
		|| activitygroupio.swap_snapshot(ancestor, device, false, &data[0]).bytes != ?u64(0) {
		return error('swap charge survived unmapping or the local limit remained set')
	}
	if group_swap_denials(descendant, device, &data[0])! != leaf_denials
		|| group_swap_denials(ancestor, device, &data[0])! != ancestor_denials {
		return error('swap denials did not survive quota changes and worker exits')
	}
	report('HWTEST CASE verified swap limit denials retained after exit and quota changes: leaf ${leaf_denials}, ancestor ${ancestor_denials} PASS')
	for file in ['memory.swap.current', 'memory.swap.max']! {
		source := sibling + '/' + file
		target := leaf + '/' + file
		if C.mount(&char(source.str), &char(target.str), unsafe { nil }, u64(C.MS_BIND), unsafe { nil }) != 0 {
			return error('bind a sibling swap control over ${file}: errno ${last_error()}')
		}
		verified := activitygroupio.swap_snapshot(descendant, device, false, &data[0])
		if C.umount2(&char(target.str), 0) != 0 { return error('unmount the substitute ${file}') }
		expected := if file == 'memory.swap.current' {
			activitygroupio.SwapSnapshot{max_bytes: u64(max_u64)}
		} else {
			activitygroupio.SwapSnapshot{bytes: u64(0)}
		}
		if verified != expected {
			return error('swap reader accepted a substitute or lost the independent control')
		}
	}
	source := sibling + '/resource.pressure'
	target := leaf + '/resource.pressure'
	if C.mount(&char(source.str), &char(target.str), unsafe { nil }, C.MS_BIND, unsafe { nil }) != 0 {
		return error('bind pressure snapshot over swap denials: errno ${last_error()}')
	}
	pressure := activitygroupio.pressure_snapshot(descendant, device, &data[0])
	if C.umount2(&char(target.str), 0) != 0 { return error('unmount the substitute pressure snapshot') }
	if pressure != none || activitygroupio.swap_snapshot(descendant, device, false, &data[0]) != final {
		return error('swap denials accepted a substitute or changed the separate swap controls')
	}
	report('HWTEST CASE verified swap limit denials refuse a same-device bind PASS')
	report('HWTEST CASE verified hierarchical swap charge, configured limits and same-device bind refusal PASS')
}

fn check_migration() ! {
	pid := i32(C.fork())
	if pid < 0 { return error('fork failed') }
	if pid == 0 {
		for { C.pause() }
	}
	expect_counts(parent, 2, 2)!
	write_control(branch + '/pids.max', '0', 0)!
	expect_group_task_history(branch, 0, 0)!
	write_control(leaf + '/cgroup.procs', pid.str(), C.EAGAIN)!
	expect_group_task_history(branch, 0, 1)!
	expect_group_task_history(leaf, 0, 0)!
	expect_counts(parent, 2, 2)!
	write_control(branch + '/pids.max', 'max', 0)!
	write_control(leaf + '/cgroup.procs', pid.str(), 0)!
	check_identity('/proc/${pid}', leaf, '/workload/branch/leaf')!
	expect_counts(parent, 1, 2)!
	expect_counts(branch, 0, 1)!
	expect_counts(leaf, 1, 1)!
	expect_counts(sibling, 0, 0)!
	expect_group_tasks(parent, false, 2, activitygroupio.unlimited_tasks)!
	expect_group_tasks(branch, false, 1, activitygroupio.unlimited_tasks)!
	expect_group_tasks(leaf, false, 1, activitygroupio.unlimited_tasks)!
	write_control(blocked + '/pids.max', '0', 0)!
	expect_group_task_history(blocked, 0, 0)!
	write_control(blocked + '/cgroup.procs', pid.str(), C.EAGAIN)!
	expect_counts(leaf, 1, 1)!
	expect_counts(blocked, 0, 0)!
	expect_group_tasks(blocked, false, 0, 0)!
	expect_group_task_history(blocked, 0, 1)!
	write_control(sibling + '/cgroup.procs', pid.str(), 0)!
	expect_counts(branch, 0, 0)!
	expect_counts(sibling, 1, 1)!
	expect_group_tasks(branch, false, 0, activitygroupio.unlimited_tasks)!
	expect_group_task_history(branch, 1, 1)!
	expect_group_task_history(leaf, 1, 0)!
	expect_group_tasks(sibling, false, 1, activitygroupio.unlimited_tasks)!
	mut info := C.siginfo_t{}
	if C.kill(pid, C.SIGKILL) != 0 || C.waitid(C.P_PID, u32(pid), &info, C.WEXITED | C.WNOWAIT) != 0 {
		return error('failed to leave child exiting and unreaped')
	}
	expect_counts(sibling, 0, 0)!
	expect_counts(parent, 1, 1)!
	reap(pid, C.SIGKILL)!
	expect_group_tasks(parent, false, 1, activitygroupio.unlimited_tasks)!
	expect_group_task_history(parent, 2, 0)!
	expect_group_task_history(sibling, 1, 0)!
	report('HWTEST CASE fork, nested and sibling migration, admission rollback and unreaped exit PASS')
	report('HWTEST CASE verified peak tasks and quota denials at the rejecting group PASS')
}

fn wait_for_pipe(arg voidptr) voidptr {
	mut token := u8(0)
	return if C.read(i32(isize(arg)), unsafe { &token }, 1) == 1 {
		unsafe { nil }
	} else {
		voidptr(1)
	}
}

fn check_threads() ! {
	mut pipe := [2]i32{}
	if unsafe { C.pipe(&pipe[0]) } != 0 { return error('cannot create thread pipe') }
	defer {
		C.close(pipe[0])
		C.close(pipe[1])
	}
	mut worker := C.pthread_t{}
	if C.pthread_create(&worker, unsafe { nil }, wait_for_pipe, voidptr(isize(pipe[0]))) != 0 {
		return error('cannot create companion thread')
	}
	expect_counts(parent, 1, 1)!
	write_control(parent + '/pids.max', '64', 0)!
	expect_group_tasks(parent, false, 2, 64)!
	if C.write(pipe[1], c'x', 1) != 1 || C.pthread_join(worker, unsafe { nil }) != 0 {
		return error('cannot join companion thread')
	}
	expect_counts(parent, 1, 1)!
	expect_group_tasks(parent, false, 1, 64)!
	write_control(parent + '/pids.max', 'max', 0)!
	expect_group_tasks(parent, false, 1, activitygroupio.unlimited_tasks)!
	report('HWTEST CASE one process and two tasks PASS')
	report('HWTEST CASE verified group task count and configured limit PASS')
}

fn check_child_namespace(group_fd i32, ancestor_fd i32, outside_identity i32, parent_identity i32) ! {
	if C.unshare(C.CLONE_NEWCGROUP | C.CLONE_NEWPID) != 0 {
		return error('unshare: errno ${last_error()}')
	}
	mut byte := u8(0)
	if C.pread(ancestor_fd, unsafe { &byte }, 1, 0) != -1 || last_error() != C.EACCES {
		return error('cgroup namespace could inspect ancestor through an inherited descriptor')
	}
	expect_at(group_fd, 2, 2)!
	check_identity('/proc/self', parent, '/')!
	directory := open_group(parent)!
	defer { C.close(directory) }
	mut data := [768]u8{}
	device := u64(os.stat(parent + counts_name)!.dev)
	cpu := activitygroupio.cpu_times(directory, device, true, &data[0])
	if cpu.usage_ns == none || cpu.throttled_ns == none {
		return error('namespace root hid the real group CPU time')
	}
	limit := activitygroupio.cpu_limit(directory, device, &data[0]) or {
		return error('namespace root hid the real group CPU setting')
	}
	if limit.quota_us != none || limit.period_us != 100000 {
		return error('namespace root reported a different group CPU setting')
	}
	if activitygroupio.charged_memory_bytes(directory, device, &data[0]) == none {
		return error('namespace root hid the real group memory charge')
	}
	if read_at(outside_identity, 0, 256)! != '' {
		return error('cgroup namespace could identify an outside process count file')
	}
	pid := i32(C.fork())
	if pid == 0 {
		expect_at(group_fd, 1, 1) or {
			report('PID namespace: ${err}')
			C._exit(1)
		}
		identity := read_at(parent_identity, 0, 256) or {
			C._exit(1)
			''
		}
		if identity != '' {
			report('PID namespace exposed an invisible process count identity')
			C._exit(1)
		}
		members := os.read_file(parent + '/cgroup.procs') or {
			C._exit(1)
			''
		}
		C._exit(if os.getpid() == 1 && members == '1\n' { 0 } else { 1 })
	}
	reap(pid, 0)!
	if C.setgid(1000) != 0 || C.setuid(1000) != 0 || C.geteuid() != 1000 {
		return error('could not become the ordinary group reader')
	}
	check_identity('/proc/self', parent, '/')!
	ordinary_cpu := activitygroupio.cpu_times(directory, device, true, &data[0])
	if ordinary_cpu.user_ns == none || ordinary_cpu.system_ns == none {
		return error('ordinary namespace member could not read its split CPU time')
	}
	if ordinary_cpu.periods_elapsed == none {
		return error('ordinary namespace member could not read its elapsed CPU periods')
	}
	ordinary_memory := activitygroupio.pressure_snapshot(directory, device, &data[0]) or {
		return error('ordinary namespace member could not read its group memory snapshot')
	}
	ordinary_charge := ordinary_memory.memory_bytes or { return error('missing ordinary namespace current charge') }
	ordinary_peak := ordinary_memory.memory_peak_bytes or { return error('missing ordinary namespace peak charge') }
	if ordinary_peak < ordinary_charge || ordinary_peak < memory_workload {
		return error('ordinary namespace member did not see the ancestor\'s peak charge')
	}
	group_pressure(directory, device, &data[0])!
	memory_controls := group_memory_controls(directory, device, &data[0])!
	if memory_controls.max_bytes != u64(max_u64) || memory_controls.high_bytes != u64(max_u64) {
		return error('ordinary namespace member could not read its memory limits and events')
	}
	expect_memory_oom_events(directory, device, &data[0], 0, 0)!
	expect_memory_oom_policy(directory, device, &data[0], .whole_group)!
	swap := activitygroupio.swap_snapshot(directory, device, true, &data[0])
	if swap.bytes != ?u64(0) || swap.max_bytes != ?u64(max_u64) {
		return error('ordinary namespace member could not read group swap controls')
	}
	if (ordinary_memory.swap_limit_events or { u64(0) }) == 0 {
		return error('ordinary namespace member could not read ancestor swap limit denials')
	}
	expect_group_tasks(parent, true, 2, activitygroupio.unlimited_tasks)!
	expect_descendant_groups(directory, device, &data[0], 4)!
	expect_topology_limits(directory, device, &data[0], 9, 4)!
	expect_local_freeze(directory, device, &data[0], false)!
	tasks := read_group_tasks(parent, true)!
	peak := tasks.peak or { return error('ordinary namespace member could not read its task peak') }
	denials := tasks.denials or { return error('ordinary namespace member could not read its task denials') }
	if peak < 2 || denials != 0 { return error('ordinary namespace member saw incorrect task history') }
	mut disk_data := [activitygroupio.disk_stat_read_limit]u8{}
	io := activitygroupio.disk_io(directory, device, true, &disk_data[0], disk_data.len) or {
		return error('ordinary namespace member could not read its group disk totals')
	}
	if io.read_bytes < group_disk_page || io.write_bytes < group_disk_page
		|| io.read_ops == 0 || io.write_ops == 0 {
		return error('group namespace root lost the disk activity of its exited descendant')
	}
	expect_disk_limits(directory, device, &disk_data[0], disk_data.len, activitygroupio.DiskLimits{1, false, true})!
}

fn check_namespaces(group_fd i32, ancestor_fd i32) ! {
	write_control(parent + '/memory.oom.group', '1', 0)!
	defer { write_control(parent + '/memory.oom.group', '0', 0) or {} }
	write_control(parent + '/cgroup.max.descendants', '9', 0)!
	write_control(parent + '/cgroup.max.depth', '4', 0)!
	outside := i32(C.fork())
	if outside < 0 { return error('outside process fork failed') }
	if outside == 0 {
		for { C.pause() }
	}
	defer {
		C.kill(outside, C.SIGKILL)
		reap(outside, C.SIGKILL) or {}
	}
	write_control(hierarchy + '/cgroup.procs', outside.str(), 0)!
	outside_identity := open_read('/proc/${outside}/cgroup_identity')!
	defer { C.close(outside_identity) }
	parent_identity := open_read('/proc/self/cgroup_identity')!
	defer { C.close(parent_identity) }
	if read_at(outside_identity, 0, 256)! == '' || read_at(parent_identity, 0, 256)! == '' {
		return error('root could not read the fixture identities')
	}
	pid := i32(C.fork())
	if pid == 0 {
		check_child_namespace(group_fd, ancestor_fd, outside_identity, parent_identity) or {
			report('namespace: ${err}')
			C._exit(1)
		}
		C._exit(0)
	}
	reap(pid, 0)!
	expect_at(group_fd, 1, 1)!
	report('HWTEST CASE ordinary UID read its namespace root split CPU time PASS')
	report('HWTEST CASE ordinary UID read its namespace root elapsed CPU periods PASS')
	report('HWTEST CASE ordinary UID read its namespace root memory charge PASS')
	report('HWTEST CASE ordinary UID read its namespace root peak memory charge PASS')
	report('HWTEST CASE ordinary UID read its namespace root pressure PASS')
	report('HWTEST CASE ordinary UID read its namespace root memory limits and events PASS')
	report('HWTEST CASE ordinary UID read its namespace root OOM counters PASS')
	report('HWTEST CASE ordinary UID read its namespace root whole-group OOM policy PASS')
	report('HWTEST CASE ordinary UID read its namespace root swap usage and limit PASS')
	report('HWTEST CASE ordinary UID read its namespace root swap limit denials PASS')
	report('HWTEST CASE ordinary UID read its namespace root disk totals PASS')
	report('HWTEST CASE ordinary UID read its namespace root configured disk limit devices and rate types PASS')
	report('HWTEST CASE ordinary UID read its namespace root task count, limit, peak and denials PASS')
	report('HWTEST CASE ordinary UID read its namespace root descendant groups PASS')
	report('HWTEST CASE ordinary UID read its namespace root topology limits PASS')
	report('HWTEST CASE ordinary UID read its namespace root local freeze PASS')
	report('HWTEST CASE caller PID and cgroup namespaces guard inherited count and identity descriptors PASS')
}

fn check_retention(fd i32) ! {
	identity_fd := open_read('/proc/self/cgroup_identity')!
	defer { C.close(identity_fd) }
	topology_fd := open_read(parent + '/cgroup.stat')!
	defer { C.close(topology_fd) }
	descendants_limit_fd := open_read(parent + '/cgroup.max.descendants')!
	defer { C.close(descendants_limit_fd) }
	depth_limit_fd := open_read(parent + '/cgroup.max.depth')!
	defer { C.close(depth_limit_fd) }
	freeze_fd := open_read(parent + '/cgroup.freeze')!
	defer { C.close(freeze_fd) }
	disk_fd := open_read(parent + '/io.stat')!
	defer { C.close(disk_fd) }
	disk_limit_fd := open_read(parent + '/io.max')!
	defer { C.close(disk_limit_fd) }
	oom_fd := open_read(leaf + '/memory.events')!
	defer { C.close(oom_fd) }
	oom_policy_fd := open_read(leaf + '/memory.oom.group')!
	defer { C.close(oom_policy_fd) }
	pressure_fd := open_read(parent + '/resource.pressure')!
	defer { C.close(pressure_fd) }
	tasks_fd := open_read(parent + '/pids.current')!
	defer { C.close(tasks_fd) }
	task_limit_fd := open_read(parent + '/pids.max')!
	defer { C.close(task_limit_fd) }
	task_peak_fd := open_read(parent + '/pids.peak')!
	defer { C.close(task_peak_fd) }
	task_denials_fd := open_read(parent + '/pids.events')!
	defer { C.close(task_denials_fd) }
	slab_fd := open_read('/proc/slabinfo')!
	defer { C.close(slab_fd) }
	mut buffer := [64]u8{}
	mut disk_data := [activitygroupio.disk_stat_read_limit]u8{}
	mut before := [4096]u8{}
	mut after := [4096]u8{}
	for _ in 0 .. 32 {
		if C.pread(fd, unsafe { &buffer[0] }, 64, 0) != 19
			|| C.pread(identity_fd, unsafe { &buffer[0] }, 64, 0) <= 0
			|| C.pread(topology_fd, unsafe { &buffer[0] }, 64, 0) <= 0
			|| C.pread(descendants_limit_fd, unsafe { &buffer[0] }, 64, 0) != 4
			|| C.pread(depth_limit_fd, unsafe { &buffer[0] }, 64, 0) != 4
			|| C.pread(freeze_fd, unsafe { &buffer[0] }, 64, 0) != 2
			|| C.pread(tasks_fd, unsafe { &buffer[0] }, 64, 0) != 2
			|| C.pread(task_limit_fd, unsafe { &buffer[0] }, 64, 0) != 4
			|| C.pread(task_peak_fd, unsafe { &buffer[0] }, 64, 0) < 2
			|| C.pread(task_denials_fd, unsafe { &buffer[0] }, 64, 0) != 6
			|| C.pread(oom_fd, unsafe { &disk_data[0] }, disk_data.len, 0) <= 0
			|| C.pread(oom_policy_fd, unsafe { &buffer[0] }, 64, 0) != 2
			|| C.pread(pressure_fd, unsafe { &disk_data[0] }, disk_data.len, 0) <= 0
			|| C.pread(disk_limit_fd, unsafe { &disk_data[0] }, disk_data.len, 0) <= 0
			|| C.pread(disk_fd, unsafe { &disk_data[0] }, disk_data.len, 0) <= 0 {
			return error('warmup read failed')
		}
	}
	// Drain deferred VFS name/lookup reclamation from fixture setup.
	C.sleep(7)
	mut consecutive := 0
	for _ in 0 .. 6 {
		baseline := C.pread(slab_fd, unsafe { &before[0] }, 4095, 0)
		for _ in 0 .. 1000 {
			if C.pread(fd, unsafe { &buffer[0] }, 64, 0) != 19
				|| C.pread(identity_fd, unsafe { &buffer[0] }, 64, 0) <= 0
				|| C.pread(topology_fd, unsafe { &buffer[0] }, 64, 0) <= 0
				|| C.pread(descendants_limit_fd, unsafe { &buffer[0] }, 64, 0) != 4
				|| C.pread(depth_limit_fd, unsafe { &buffer[0] }, 64, 0) != 4
				|| C.pread(freeze_fd, unsafe { &buffer[0] }, 64, 0) != 2
				|| C.pread(tasks_fd, unsafe { &buffer[0] }, 64, 0) != 2
				|| C.pread(task_limit_fd, unsafe { &buffer[0] }, 64, 0) != 4
				|| C.pread(task_peak_fd, unsafe { &buffer[0] }, 64, 0) < 2
				|| C.pread(task_denials_fd, unsafe { &buffer[0] }, 64, 0) != 6
				|| C.pread(oom_fd, unsafe { &disk_data[0] }, disk_data.len, 0) <= 0
				|| C.pread(oom_policy_fd, unsafe { &buffer[0] }, 64, 0) != 2
				|| C.pread(pressure_fd, unsafe { &disk_data[0] }, disk_data.len, 0) <= 0
				|| C.pread(disk_limit_fd, unsafe { &disk_data[0] }, disk_data.len, 0) <= 0
				|| C.pread(disk_fd, unsafe { &disk_data[0] }, disk_data.len, 0) <= 0 {
				return error('repeated read failed')
			}
		}
		final := C.pread(slab_fd, unsafe { &after[0] }, 4095, 0)
		if baseline <= 0 || final <= 0 { return error('could not sample slab classes') }
		if final == baseline && unsafe { C.memcmp(&before[0], &after[0], usize(baseline)) } == 0 {
			consecutive++
			if consecutive == 2 {
				report('HWTEST CASE two consecutive batches of 1000 count, identity, task, OOM and disk-stat reads kept all slab classes flat PASS')
				report('HWTEST CASE the repeated read batches included pressure snapshots with peak charged memory PASS')
				report('HWTEST CASE the repeated read batches included cgroup topology and limits PASS')
				report('HWTEST CASE the repeated read batches included cgroup local freeze PASS')
				return
			}
		} else {
			consecutive = 0
		}
	}
	before_text := unsafe { tos_clone(&before[0]) }
	after_text := unsafe { tos_clone(&after[0]) }
	return error('slab classes did not settle during consecutive 1000-read batches\n${before_text}\n${after_text}')
}

fn run() ! {
	os.mkdir(hierarchy)!
	if C.mount(c'none', &char(hierarchy.str), c'cgroup2', 0, unsafe { nil }) != 0 {
		return error('cgroup2 mount: errno ${last_error()}')
	}
	for group in [parent, branch, leaf, sibling, blocked] {
		os.mkdir(group)!
		expect_counts(group, 0, 0)!
	}
	check_group_descendants()!
	check_group_topology_limits()!
	check_group_local_freeze()!
	{
		descendant := open_group(leaf)!
		defer { C.close(descendant) }
		device := u64(os.stat(leaf + counts_name)!.dev)
		mut data := [256]u8{}
		if activitygroupio.cpu_times(descendant, device, false, &data[0]).periods_elapsed != ?u64(0) {
			return error('the verified CPU period counter for a fresh group did not read zero')
		}
	}
	group_fd := open_read(parent + counts_name)!
	defer { C.close(group_fd) }
	ancestor_fd := open_read(hierarchy + counts_name)!
	defer { C.close(ancestor_fd) }
	expect_at(ancestor_fd, 1, 1)!
	check_identity('/proc/self', hierarchy, '/')!
	write_control(parent + '/cgroup.procs', '0', 0)!
	expect_at(ancestor_fd, 0, 1)!
	expect_at(group_fd, 1, 1)!
	check_identity('/proc/self', parent, '/workload')!
	if read_at(group_fd, 0, 7)! != 'direct ' || read_at(group_fd, 7, 64)! != '1\nsubtree 1\n'
		|| read_at(group_fd, 19, 64)! != '' || os.stat(parent + counts_name)!.mode & 0o777 != 0o444 {
		return error('partial-read, EOF or mode mismatch')
	}
	check_migration()!
	check_threads()!
	check_task_control_mounts()!
	check_group_cpu()!
	check_group_memory()!
	check_group_oom_policy()!
	check_group_swap()!
	check_group_disk_io()!
	check_retention(group_fd)!
	check_namespaces(group_fd, ancestor_fd)!
}

fn main() {
	report('HWTEST START process-counts')
	run() or {
		report('HWTEST FAIL process-counts: ${err}')
		C.reboot(C.RB_POWER_OFF)
		exit(1)
	}
	report('HWTEST PASS process-counts')
	C.reboot(C.RB_POWER_OFF)
}
