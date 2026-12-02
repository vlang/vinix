// SPDX-License-Identifier: GPL-2.0-or-later
module linuxkpi

import katomic
import proc
import sched
import x86.cpu
import x86.cpu.local as cpulocal

// Consume no pending request and do not schedule from this operation. The
// native scheduler still owns IPI acknowledgement and actual dispatch.
@[export: 'preempt_fold_need_resched']
fn fold_reschedule() {
	ints := cpu.interrupt_toggle(false)
	index := cpulocal.current().cpu_number
	if sched.reschedule_requested(index) {
		preempt_pending[index] = true
	}
	cpu.interrupt_toggle(ints)
}

@[export: 'vinix_linuxkpi_cpu_capacity']
fn scheduler_cpu_capacity(index i32) uint {
	return uint(sched.cpu_capacity(u64(index)))
}

// A running task may have been stolen from a different run queue. When it
// is off CPU, report its latest queue assignment. A caller must hold the
// task view's owner, but need not hold the run queue or the task lock.
@[export: 'vinix_linuxkpi_task_cpu']
fn task_cpu(owner voidptr) u32 {
	task := unsafe { &proc.Thread(owner) }
	running := katomic.load(&task.running_on)
	return if running == u64(-1) { katomic.load(&task.queue_cpu) } else { u32(running) }
}

@[export: 'rt_prio']
fn realtime_priority(priority i32) i32 {
	return i32(priority <= proc.rt_priority_max)
}

// Every published task initializes its own nice value. The owner may have
// exited or detached from its process while the Linux view remains pinned.
@[export: 'vinix_linuxkpi_task_nice']
fn task_nice(owner voidptr) i32 {
	task := unsafe { &proc.Thread(owner) }
	return i32(katomic.load(&task.sched_nice_override))
}

@[export: 'vinix_linuxkpi_task_realtime']
fn task_realtime(owner voidptr) bool {
	task := unsafe { &proc.Thread(owner) }
	return proc.sched_policy_is_realtime(int(katomic.load(&task.linuxkpi_policy)))
}

@[export: 'vinix_linuxkpi_task_effective_realtime']
fn task_effective_realtime(owner voidptr) i32 {
	task := unsafe { &proc.Thread(owner) }
	return i32(proc.sched_policy_is_realtime(int(katomic.load(&task.linuxkpi_policy)))
		|| katomic.load(&task.pi_rank) >= proc.rank_realtime_base)
}

@[export: 'vinix_linuxkpi_task_nice_ioclass']
fn task_nice_ioclass(owner voidptr) i32 {
	task := unsafe { &proc.Thread(owner) }
	return i32(proc.fallback_io_priority_class(int(katomic.load(&task.linuxkpi_policy))))
}
