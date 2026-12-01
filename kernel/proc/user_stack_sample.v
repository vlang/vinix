// SPDX-License-Identifier: GPL-2.0-or-later
module proc

import lib
import memory
import memory.mmap

struct UserStackSnapshot {
	syscall SyscallSample
	pagemap &memory.Pagemap = unsafe { nil }
}

fn capture_user_stack(pid int, tid int, identity u64) ?UserStackSnapshot {
	lock_table()
	defer { unlock_table() }
	t := inspect_sample_task_locked(pid, tid, identity, true)?
	sample := collect_syscall_sample_locked(t)
	if sample.sequence == 0 || t.process.pagemap == unsafe { nil } { return UserStackSnapshot{} }
	return UserStackSnapshot{
		syscall: sample
		pagemap: retain_inspection_locked(t.process.pagemap)
	}
}

fn stack_syscall_current(pid int, tid int, identity u64, snapshot UserStackSnapshot) ?bool {
	lock_table()
	defer { unlock_table() }
	t := inspect_sample_task_locked(pid, tid, identity, true)?
	return voidptr(t.process.pagemap) == voidptr(snapshot.pagemap)
		&& collect_syscall_sample_locked(t).sequence == snapshot.syscall.sequence
}

pub fn user_stack_sample_text(pid int, tid int, identity u64) ?string {
	snapshot := capture_user_stack(pid, tid, identity)?
	if snapshot.pagemap == unsafe { nil } { return 'running\n' }
	defer { memory.release_inspection(snapshot.pagemap) }
	sample := snapshot.syscall
	pcs, count := mmap.sample_user_stack(snapshot.pagemap, sample.sp, sample.fp, sample.pc)
	if !stack_syscall_current(pid, tid, identity, snapshot)? { return 'running\n' }
	if count == 0 { return 'unavailable\n' }
	mut text := unsafe { &lib.Text(C.vinix_stack_alloc(sizeof(lib.Text))) }
	unsafe { *text = lib.new_text(count * 19) }
	for i in 0 .. count {
		text.add('0x')
		text.add_radix(pcs[i], 16, 0)
		text.add_byte(`\n`)
	}
	return lib.finish_text(*text)
}
