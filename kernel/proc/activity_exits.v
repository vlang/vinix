// SPDX-License-Identifier: GPL-2.0-or-later
@[has_globals]
module proc

import katomic
import memory.mmap
import time

pub const activity_exit_capacity = 256

pub struct ActivityExit {
pub mut:
	pid            i32
	status         i32
	accounting_id  u64
	at_ns          u64
	cpu_ns         u64
	gpu_ns         u64
	peak_rss_bytes u64
	received_bytes u64
	sent_bytes     u64
	wakeups        u64
}

pub struct CrashStack {
pub:
	count  u32
	frames [mmap.user_stack_max_frames]u64
}

pub struct ActivityCrash {
pub mut:
	pid           i32
	signal        i32
	accounting_id u64
	at_ns         u64
	frame_count   u32
	reserved      u32
	frames        [mmap.user_stack_max_frames]u64
}

struct RetainedActivityExit {
	record    ActivityExit
	stack     CrashStack
	identity  InspectionIdentity
	pid_ns    u64
	local_pid i32
}

__global (
	activity_exits      [activity_exit_capacity]RetainedActivityExit
	activity_exit_next  int
	activity_exit_count int
)

// The caller has joined sibling threads and charged their final CPU time.
// The ring and every record copy are protected by the process table lock.
pub fn record_activity_exit(target &Process, status int, stack &CrashStack) {
	lock_table()
	defer { unlock_table() }
	namespaced := numbers_own(target.numbered_in)
	identity := inspection_identity(target)
	activity_exits[activity_exit_next] = RetainedActivityExit{
		record:    ActivityExit{
			pid:            i32(target.pid)
			status:         i32(status)
			accounting_id:  target.accounting_id
			at_ns:          time.monotonic_ns()
			cpu_ns:         target.cpu_time_ns
			gpu_ns:         if has_gpu_accounting() { target.gpu_time_ns } else { max_u64 }
			peak_rss_bytes: target.peak_rss_bytes
			received_bytes: katomic.load(&target.net_recv_bytes)
			sent_bytes:     katomic.load(&target.net_send_bytes)
			wakeups:        katomic.load(&target.event_wakeups)
		}
		stack:     if identity.dumpable == 1 { *stack } else { CrashStack{} }
		identity:  identity
		pid_ns:    if namespaced { target.numbered_in.id } else { u64(0) }
		local_pid: i32(target.ns_pid)
	}
	activity_exit_next = (activity_exit_next + 1) % activity_exit_capacity
	if activity_exit_count < activity_exit_capacity { activity_exit_count++ }
}

pub fn copy_activity_exits(records voidptr, capacity int, crashes bool) int {
	lock_table()
	defer { unlock_table() }
	caller := current_thread().process
	viewer := caller.numbered_in
	namespaced := numbers_own(viewer)
	mut count := 0
	for position in 0 .. activity_exit_count {
		if count == capacity { break }
		index := (activity_exit_next + activity_exit_capacity - 1 - position) % activity_exit_capacity
		record := &activity_exits[index]
		if crashes && record.stack.count == 0 { continue }
		if namespaced && record.pid_ns != viewer.id { continue }
		if !inspection_exit_allowed(caller, record.identity) { continue }
		pid := if namespaced { record.local_pid } else { record.record.pid }
		if crashes {
			mut dest := unsafe { &ActivityCrash(&u8(records) + count * int(sizeof(ActivityCrash))) }
			unsafe {
				*dest = ActivityCrash{
					pid: pid
					signal: record.record.status & 0x7f
					accounting_id: record.record.accounting_id
					at_ns: record.record.at_ns
					frame_count: record.stack.count
					frames: record.stack.frames
				}
			}
		} else {
			mut dest := unsafe { &ActivityExit(&u8(records) + count * int(sizeof(ActivityExit))) }
			unsafe { *dest = record.record }
			dest.pid = pid
		}
		count++
	}
	return count
}
