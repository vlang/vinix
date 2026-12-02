// SPDX-License-Identifier: GPL-2.0-or-later
@[has_globals]
module proc

import katomic
import kbudget
import klock

// An open event owns the clock, but the clock never pins a Thread or Process.
// The task-clock lock serializes its borrowed task pointer, exec transfer,
// final count and all references. FD replacement can drop the last clock
// reference under an FD-table lock, so this code never takes the process-table
// lock. Live reads take the accounting lock after the task-clock lock.
__global task_perf_lock klock.Lock

pub struct TaskPerfSample {
pub:
	elapsed_ns   u64
	switches     u64
	minor_faults u64
	major_faults u64
}

pub struct TaskPerfClock {
mut:
	task       &Thread = unsafe { nil }
	references u64
	paused     bool
	final      TaskPerfSample
	charge     kbudget.Charge
}

pub fn retain_current_task_perf_clock() ?&TaskPerfClock {
	mut task := current_thread()
	task_perf_lock.acquire()
	defer { task_perf_lock.release() }
	if task.perf_clock == unsafe { nil } {
		charge := reserve_kernel(.file, 128)?
		task.perf_clock = &TaskPerfClock{task: task, charge: charge} @[freed]
	}
	mut clock := task.perf_clock
	clock.references++
	return clock
}

pub fn (mut clock TaskPerfClock) release() {
	task_perf_lock.acquire()
	clock.references--
	if clock.references != 0 {
		task_perf_lock.release()
		return
	}
	if clock.task != unsafe { nil } { clock.task.perf_clock = unsafe { nil } }
	task_perf_lock.release()
	kbudget.release(clock.charge)
	unsafe { free(voidptr(clock)) }
}

fn task_perf_sample(task &Thread, elapsed_ns u64) TaskPerfSample {
	return TaskPerfSample{
		elapsed_ns: elapsed_ns
		switches: katomic.load(&task.usage.voluntary_switches) + katomic.load(&task.usage.involuntary_switches)
		minor_faults: katomic.load(&task.usage.minor_faults)
		major_faults: katomic.load(&task.usage.major_faults)
	}
}

pub fn (clock &TaskPerfClock) sample() TaskPerfSample {
	task_perf_lock.acquire()
	defer { task_perf_lock.release() }
	if clock.task == unsafe { nil } || clock.paused { return clock.final }
	// thread_cpu_time also serializes the current scheduled slice against
	// IRQ accounting. Exec pauses here before changing the task's owner.
	return task_perf_sample(clock.task, thread_cpu_time(clock.task, 0))
}

pub fn pause_task_perf_clock_for_exec(mut task Thread) {
	task_perf_lock.acquire()
	defer { task_perf_lock.release() }
	if task.perf_clock == unsafe { nil } { return }
	// A scheduler tick may have resumed the old task after its last
	// charge. Commit any new slice before pausing, so the replacement's
	// inherited accounting can never be below this frozen sample.
	mut owner := task.process
	owner.cpu_lock.acquire()
	charge_cpu_locked(mut task, cpu_time_now_ns())
	task.scheduled_at_ns = 0
	task.perf_clock.final = task_perf_sample(task, task.cpu_time_ns)
	task.perf_clock.paused = true
	owner.cpu_lock.release()
}

pub fn transfer_task_perf_clock(mut old_task Thread, mut new_task Thread) {
	task_perf_lock.acquire()
	defer { task_perf_lock.release() }
	clock := old_task.perf_clock
	if clock == unsafe { nil } { return }
	old_task.perf_clock = unsafe { nil }
	new_task.perf_clock = clock
	new_task.perf_clock.task = new_task
	new_task.perf_clock.paused = false
}

// Called before the exiting task changes Process, or after a sibling has
// stopped it on all CPUs. Future reads retain only the final sample.
pub fn retire_task_perf_clock(mut task Thread) {
	task_perf_lock.acquire()
	defer { task_perf_lock.release() }
	mut clock := task.perf_clock
	if clock == unsafe { nil } { return }
	if !clock.paused { clock.final = task_perf_sample(task, thread_cpu_time(task, 0)) }
	clock.task = unsafe { nil }
	task.perf_clock = unsafe { nil }
}
