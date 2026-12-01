// SPDX-License-Identifier: GPL-2.0-or-later
module proc

import errno
import lib

@[c: '__atomic_load_n']
fn C.syscall_sample_load(&u64, int) u64

@[c: '__atomic_store_n']
fn C.syscall_sample_store(&u64, u64, int)

fn C.__atomic_thread_fence(int)

struct SyscallSample {
mut:
	// Low bits distinguish an inactive, updating or published syscall.
	sequence u64
	number   u64
	args     [6]u64
	sp       u64
	pc       u64
	fp       u64
}

// Only the executing task publishes its own user-mode registers. Unlike
// gpr_state, this snapshot never contains a kernel stack or instruction PC.
pub fn (mut t Thread) begin_syscall_sample(number u64, args [6]u64, sp u64, pc u64, fp u64) {
	unsafe {
		sequence := C.syscall_sample_load(&t.syscall_sample.sequence, C.__ATOMIC_RELAXED)
		C.syscall_sample_store(&t.syscall_sample.sequence, sequence + 1, C.__ATOMIC_RELAXED)
		C.__atomic_thread_fence(C.__ATOMIC_RELEASE)
		C.syscall_sample_store(&t.syscall_sample.number, number, C.__ATOMIC_RELAXED)
		for i := 0; i < args.len; i++ {
			C.syscall_sample_store(&t.syscall_sample.args[i], args[i], C.__ATOMIC_RELAXED)
		}
		C.syscall_sample_store(&t.syscall_sample.sp, sp, C.__ATOMIC_RELAXED)
		C.syscall_sample_store(&t.syscall_sample.pc, pc, C.__ATOMIC_RELAXED)
		C.syscall_sample_store(&t.syscall_sample.fp, fp, C.__ATOMIC_RELAXED)
		C.syscall_sample_store(&t.syscall_sample.sequence, sequence + 2, C.__ATOMIC_RELEASE)
	}
}

pub fn (mut t Thread) end_syscall_sample() {
	unsafe {
		sequence := C.syscall_sample_load(&t.syscall_sample.sequence, C.__ATOMIC_RELAXED)
		C.syscall_sample_store(&t.syscall_sample.sequence, sequence + 2, C.__ATOMIC_RELEASE)
	}
}

fn sampled_task(pid int, tid int) &Thread {
	p := process_at(pid)
	if p == unsafe { nil } || p.constructing || p.exiting {
		return unsafe { nil }
	}
	id := if tid == 0 { pid } else { tid }
	if id <= 0 || id >= max_pid { return unsafe { nil } }
	t := threads_by_tid[id]
	if t == unsafe { nil } || voidptr(t.process) != voidptr(p) {
		return unsafe { nil }
	}
	return t
}

// A procfs node pins a numeric identity, never a reusable Thread pointer.
pub fn sample_task_identity(pid int, tid int) u64 {
	lock_table()
	defer { unlock_table() }
	t := sampled_task(pid, tid)
	return if t == unsafe { nil } { u64(0) } else { t.inspection_id }
}

// The table lock keeps the selected task incarnation alive and serializes
// authorization with exec and exit. Stack reads also require remote memory
// access under the caller's real credentials and pledge promises.
fn inspect_sample_task_locked(pid int, tid int, identity u64, stack bool) ?&Thread {
	t := sampled_task(pid, tid)
	if t == unsafe { nil } || identity == 0 || t.inspection_id != identity || task_state(t.process, t) == `Z` {
		errno.set(errno.esrch)
		return none
	}
	caller := current_thread().process
	if !inspection_allowed(caller, t.process, .filesystem)
		|| (stack && (!inspection_allowed(caller, t.process, .real)
			|| !pledge_allows_any(caller, pledge_proc))) {
		errno.set(errno.eperm)
		return none
	}
	return t
}

// The caller holds the table lock. Readers retry when the target is runnable
// or replaces the published syscall while it is being read.
fn collect_syscall_sample_locked(t &Thread) SyscallSample {
	caller := current_thread()
	if t.process.exec_transition || (voidptr(t) != voidptr(caller) && task_state(t.process, t) == `R`) {
		return SyscallSample{}
	}
	mut sample := SyscallSample{}
	unsafe {
		sequence := C.syscall_sample_load(&t.syscall_sample.sequence, C.__ATOMIC_ACQUIRE)
		if sequence & 3 != 2 { return SyscallSample{} }
		sample.number = C.syscall_sample_load(&t.syscall_sample.number, C.__ATOMIC_RELAXED)
		for i := 0; i < sample.args.len; i++ {
			sample.args[i] = C.syscall_sample_load(&t.syscall_sample.args[i], C.__ATOMIC_RELAXED)
		}
		sample.sp = C.syscall_sample_load(&t.syscall_sample.sp, C.__ATOMIC_RELAXED)
		sample.pc = C.syscall_sample_load(&t.syscall_sample.pc, C.__ATOMIC_RELAXED)
		sample.fp = C.syscall_sample_load(&t.syscall_sample.fp, C.__ATOMIC_RELAXED)
		C.__atomic_thread_fence(C.__ATOMIC_ACQUIRE)
		if C.syscall_sample_load(&t.syscall_sample.sequence, C.__ATOMIC_RELAXED) != sequence {
			return SyscallSample{}
		}
		if voidptr(t) != voidptr(caller) && task_state(t.process, t) == `R` {
			return SyscallSample{}
		}
		sample.sequence = sequence
	}
	return sample
}

fn collect_syscall_sample(pid int, tid int, identity u64) ?SyscallSample {
	lock_table()
	defer { unlock_table() }
	t := inspect_sample_task_locked(pid, tid, identity, false)?
	return collect_syscall_sample_locked(t)
}

pub fn syscall_sample_text(pid int, tid int, identity u64) ?string {
	sample := collect_syscall_sample(pid, tid, identity)?
	if sample.sequence == 0 { return 'running\n' }
	mut text := unsafe { &lib.Text(C.vinix_stack_alloc(sizeof(lib.Text))) }
	unsafe { *text = lib.new_text(164) }
	text.add_decimal(int(sample.number))
	for arg in sample.args { append_sample_register(mut text, arg) }
	append_sample_register(mut text, sample.sp)
	append_sample_register(mut text, sample.pc)
	text.add_byte(`\n`)
	return lib.finish_text(*text)
}

fn append_sample_register(mut text lib.Text, value u64) {
	text.add(' 0x')
	text.add_radix(value, 16, 0)
}
