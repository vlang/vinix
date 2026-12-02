@[has_globals]
module proc

import kbudget
import cgcontrol
import klock
import katomic
import lib
import aarch64.cpu
import aarch64.timer
import aarch64.cpu.local as cpulocal
import event.eventstruct

// Per-CPU current thread pointers indexed by CPU number (from TPIDR_EL1)
__global (
	per_cpu_current_thread [256]voidptr
)

pub struct Thread {
pub mut:
	// Fixed members, DO NOT MOVE (offsets match vectors.S expectations)
	running_on   u64
	self         voidptr
	errno        u64
	kernel_stack u64
	user_stack   u64
	syscall_num  u64
	// Movable members
	// During an openat2(RESOLVE_IN_ROOT) by this thread: the directory its
	// walk treats as the root, and that directory's mount context (on the
	// syscall's stack). Nil otherwise. See fs.syscall_openat_resolved.
	resolve_root       voidptr
	resolve_root_mount voidptr
	// Linux task-local, sticky across clone/fork/exec. Atomic for procfs readers.
	no_new_privs u32
	// Linux task-local securebits, including the KEEP_CAPS behavior/lock pair.
	securebits u32
	// Task-owned immutable filter head; publication and refs use seccomp_lock.
	seccomp_mode u32
	seccomp &SeccompFilter = unsafe { nil }
	user_page_fault bool
	tid int
	// The tid as the thread's pid namespace numbers it; see Process.ns_pid.
	ns_tid      int
	inspection_id u64
	perf_clock &TaskPerfClock = unsafe { nil }
	syscall_sample SyscallSample
	// Correlates a selected seccomp action with this syscall's result.
	audit_sequence u64
	// Only the synchronous executable loader consults the staged domain.
	mac_loading bool
	// execveat owns this image/directory FD until failure or loader commit.
	exec_descriptor voidptr
	exec_descriptor_number int
	is_in_queue bool
	// A filesystem change this thread made during its syscall that is not on
	// the device yet. It is flushed on the way back to userspace, or once an
	// exiting process' descriptors are closed, where no lock is held; see
	// flush_on_return in fs/ext2.
	owes_sync          bool
	l                  klock.Lock
	process            &Process = unsafe { nil }
	gpr_state          cpulocal.GPRState
	tpidr_el0          u64     // user TLS pointer (saved/restored on context switch)
	ttbr0              u64     // user page table root
	fpu_storage        voidptr // NEON/FP register state
	yield_await        klock.Lock
	timeslice          u64
	which_event        u64
	exit_value         voidptr
	pthread_exited     bool
	pthread_joinable   u32
	exited             eventstruct.Event
	sigentry           u64
	sigactions         [256]SigAction
	pending_signals    u64
	masked_signals     u64
	enqueued_by_signal bool
	job_stop_generation           u64
	job_delivered_stop_generation u64
	job_parked_generation         u64
	job_event                     eventstruct.Event
	// The signals rt_sigtimedwait(2) is waiting for on this thread, and zero
	// the rest of the time.
	sigwait_set u64
	// Per-signal origin data for Linux siginfo_t. Ordinary signals keep these
	// zero; POSIX timers populate them until delivery consumes the pending bit.
	pending_signal_codes    [64]int
	pending_signal_values   [64]u64
	pending_signal_overruns [64]int
	// Senders of the pending thread-directed signals whose bits are set in
	// pending_signal_sent; valid only while the signal is pending.
	pending_signal_sent    u64
	pending_signal_sources [64]SignalSource
	// The information of the signal this thread last claimed, taken with the
	// claim under the signal-information lock; see posixtimer.take_signal_info.
	claimed_signal  int
	claimed_timer   bool
	claimed_sent    bool
	claimed_source  SignalSource
	claimed_overrun int
	// Names, including explicit empty names, inherit from the creating task.
	comm              string
	comm_named        bool
	attached_events   [max_events]&eventstruct.Event
	attached_events_i u64
	// Valid only while this thread owns an ordinary futex wait frame. The
	// event lock publishes it to selective wakers; detach precedes clearing.
	futex_bitset u32
	// Linux thread bookkeeping
	clear_child_tid  u64  // set_tid_address()/CLONE_CHILD_CLEARTID futex word
	robust_list_head u64  // set_robust_list() head, walked on thread exit
	is_dead          bool // torn down; must never be enqueued again
	// Attached for identity/TID setup, but forbidden to run until clone publishes.
	not_started      bool
	// Physical bases of the pages backing this thread, so that they can be
	// reclaimed once nothing is executing on them any more.
	fpu_storage_phys u64
	// sigaltstack(2): where SA_ONSTACK handlers run.
	sigaltstack_sp   u64
	sigaltstack_size u64
	sigaltstack_flags u32
	on_sigaltstack   bool
	// A mask sigsuspend(2) installed temporarily. The next handler frame has to
	// carry the mask from before the call, not the one that let it through, so
	// that sigreturn puts the caller back the way POSIX promises.
	saved_mask       u64
	saved_mask_valid bool
	// Monotonic reading taken when this thread was last put on a CPU, or 0
	// when it is not running. What it owes is charged to its process at the
	// moment it is switched away, so the running total never counts a span
	// twice and never counts one that has not finished.
	scheduled_at_ns u64
	usage UsageCounters
	cpu_time_ns     u64
	// The context the last timer tick interrupted. gpr_state is written only when
	// the thread leaves its CPU or takes a signal, so for a thread that keeps its
	// CPU it is old; this is not.
	tick_pc     u64
	tick_lr     u64
	tick_sp     u64
	tick_pstate u64
	cpu_user_ns     u64
	cpu_system_ns   u64
	cpu_in_kernel   bool
	// Interrupted user context retained while async work runs on our stack.
	async_context cpulocal.GPRState
	// When this thread's CPU time was last charged to its cgroup, or 0 when it
	// is off the CPU. See charge_cgroup_cpu().
	cgroup_charged_ns u64
	// Set while the thread waits on its way back to userspace for its frozen or
	// throttled cgroup, so the scheduler treats it as stopped in userspace.
	at_user_boundary bool
	affinity_mask    u64 = u64(-1)
	queue_membership_lock klock.Lock
	queue_cpu u32
	queue_previous &Thread = unsafe { nil }
	queue_next &Thread = unsafe { nil }
	pi_rank int
	pi_closed bool
	timer_slack_ns u64 = 50000
	// The I/O priority ioprio_set(2) recorded, in the 16 bits Linux's I/O
	// context keeps, and whether this thread has such a context. See ioprio.v.
	ioprio_value   u16
	ioprio_context bool
	// personality(2), inherited by new threads and processes. See personality.v.
	personality u32
	// Default NUMA placement belongs to the thread making the allocation.
	numa_policy NumaPolicy
	numa_interleave NumaInterleaveCursor
	// Scheduling policy, priority and, under SCHED_DEADLINE, the budget left
	// in this period. Inherited by fork and by every thread a process clones,
	// and kept across exec, so `chrt -f 50 ./program` gives the program the
	// priority and not just the shell that asked for it.
	sched SchedParams
	// Per-task nice weight, including userspace threads and kernel workers.
	sched_nice_override      int
	sched_has_nice_override  bool
	kernel_thread_fail_stage int
	linuxkpi_alloc_fail_after int = -1
	// Set by a thread that has asked to give up the rest of its turn. It is
	// what tells the scheduler that an equally ranked thread may take the CPU
	// from a policy which otherwise runs to completion.
	yield_requested bool
	// The memory node this thread is at home on. Unset until a CPU first picks
	// it up, which is what claims it: the scheduler then prefers to keep it
	// there, next to the pages it faulted in. -1 means no CPU has run it yet.
	numa_node int = -1
	// Root, working directory and mount namespace of this thread's own, once
	// unshare(2) has split them off from its process'. See ThreadFS.
	fs &ThreadFS = unsafe { nil }
	// The first argument of the syscall in progress, which the result
	// overwrites in the saved registers. A restarted syscall needs it back.
	syscall_x0 u64
	// The syscall this thread is in, or -1 when it is in userspace. What
	// sysrq 't' reports for a thread that is stuck.
	syscall_nr i64 = -1
	syscall_x1 u64
	syscall_x2 u64
	syscall_x3 u64
	// What the syscall a seccomp filter turned away returns: an errno, or 0.
	seccomp_errno u64
	seccomp_return u64
	seccomp_signal SeccompSignal
	// The promises a call this thread is making broke, with pledge_set, or
	// 0; the thread is killed on its way back to userspace. And the call's
	// number, for the report. See proc/pledge.v.
	pledge_violation u64
	pledge_syscall   i64
	// Its second argument, which names the request for ioctl and fcntl.
	pledge_argument  u64
	// Set on the way out of a syscall that is being rewound to run again, for
	// the signal dispatched next to take back if its handler wants EINTR.
	restarting_syscall bool
	// Set by a sibling's exit_group() or execve(): leave at the next return to
	// userspace, once the syscall in progress has unwound.
	must_exit bool
	// How many pages this thread's process may be given from the memory the
	// kernel keeps for itself, the kernel being the one waiting on them, and
	// how many times it has been let in since it last left for userspace.
	// See userland.grant_reserve_page().
	reserve_pass   u32
	reserve_grants u32
	// A page could not be had where the thread could not wait for one, in a
	// syscall that may have held a lock. Whether a process is to be killed
	// for the memory is settled on the way out of the syscall instead.
	owes_memory bool
	// References held by code that found this thread under a lock and went on
	// using it after letting go. The reaper does not free a pinned corpse. See
	// pin_thread().
	pins int
	// Intrusive reaper links, protected by sched.reap_deferred_lock.
	reap_next   &Thread = unsafe { nil }
	reap_queued bool
	// Whoever sets this owns taking the thread down: the thread itself on its
	// way out, or a sibling tearing the process down that has given up waiting
	// for it. Never both, so nothing is released twice. A word rather than a
	// bool, since katomic.cas works on 4 and 8 bytes only.
	exit_claimed u32
	kernel_charge kbudget.Charge
 exec_scratch kbudget.Charge
 exec_depth u32
 cpu_group &CGroupAccount = unsafe { nil }
 quota_pid int
 quota_reserved bool
 quota_group &cgcontrol.Group = unsafe { nil }
 io_until_ns u64
 io_debt_group &cgcontrol.Group = unsafe { nil }
 io_epoch u64
 memory_until_ns u64
 io_context &cgcontrol.Group = unsafe { nil }
 io_context_active bool
	// Shared scheduler representation; the x86 LinuxKPI API is opt-in.
	// Zero is unpinned, with no inherited or separately allocated owner.
	linuxkpi_migration_pin u64
}

pub fn (t &Thread) current_syscall() (i64, u64) {
	return t.syscall_nr, t.syscall_x0
}

// The caller frees the text.
pub fn (t &Thread) syscall_args_text() string {
	mut text := unsafe { &lib.Text(C.vinix_stack_alloc(sizeof(lib.Text))) }
	unsafe { *text = lib.new_text(160) }
	// tick: what the last timer tick on its CPU interrupted, which is where a
	// running thread is. saved: gpr_state, from when it last left its CPU or a
	// signal was set up, which for a thread that keeps its CPU is old.
	text.add('el=')
	text.add_unsigned(cpu.read_currentel())
	text.add(' tick_pc=0x')
	text.add_radix(t.tick_pc, 16, 0)
	text.add(' tick_lr=0x')
	text.add_radix(t.tick_lr, 16, 0)
	text.add(' tick_sp=0x')
	text.add_radix(t.tick_sp, 16, 0)
	text.add(' tick_pstate=0x')
	text.add_radix(t.tick_pstate, 16, 0)
	text.add(' saved_pc=0x')
	text.add_radix(t.gpr_state.pc, 16, 0)
	text.add(' lr=0x')
	text.add_radix(t.gpr_state.x30, 16, 0)
	text.add(' sp=0x')
	text.add_radix(t.gpr_state.sp, 16, 0)
	text.add(' pstate=0x')
	text.add_radix(t.gpr_state.pstate, 16, 0)
	text.add(' ')
	text.add('x1=0x')
	text.add_radix(t.syscall_x1, 16, 0)
	text.add(' x2=0x')
	text.add_radix(t.syscall_x2, 16, 0)
	text.add(' x3=0x')
	text.add_radix(t.syscall_x3, 16, 0)
	text.add(' blocked=0x')
	text.add_radix(t.masked_signals, 16, 0)
	text.add(' pending=0x')
	text.add_radix(t.pending_signals, 16, 0)
	text.add(' cpu=')
	if t.running_on == u64(-1) {
		text.add('-')
	} else {
		text.add_unsigned(t.running_on)
	}
	text.add(if t.is_in_queue { ' queued=true' } else { ' queued=false' })
	// Two dumps apart, CPU time that grew means the thread is spinning; a
	// wait says it is asleep on events instead.
	text.add(' ran_ms=')
	text.add_unsigned(t.cpu_time_ns / 1000000)
	text.add(' waiting_on=')
	text.add_unsigned(t.attached_events_i)
	return text.str()
}

// What a wait a signal interrupted reports: a restart once the signal is
// handled, which the AArch64 syscall exit knows how to do.
pub const interrupted_errno = 512

pub fn current_thread() &Thread {
	// A timer may migrate us after reading the CPU number. Keep the slot
	// lookup on that CPU, then restore the caller's complete interrupt mask.
	saved := cpu.interrupt_save()
	cpu_num := cpu.read_tpidr_el1()
	thrd := unsafe { &Thread(per_cpu_current_thread[cpu_num]) }
	cpu.interrupt_restore(saved)
	return thrd
}

pub fn set_current_thread(cpu_num u64, thrd &Thread) {
	per_cpu_current_thread[cpu_num] = voidptr(thrd)
}

// ── Thread lifetime ─────────────────────────────────────────────────────────
//
// A Thread's memory goes back to the heap a little after the thread dies: the
// scheduler's reaper frees each corpse when the next thread dies on the same
// CPU. Until it dies, the tid table and its process' thread list are how the
// rest of the kernel finds it, and a dying thread takes itself out of both --
// under pid_lock and its process' threads_lock -- before it gets that far. So a
// thread found through either is alive for as long as that lock is held, and
// not a moment longer.
//
// Signalling a thread, reading its process or stopping it all happen after the
// lock is gone, and with Go's threads coming and going on every CPU a corpse
// was sometimes freed, and its memory handed to a new thread, in between. The
// signal or the stop then landed on an unrelated thread. Code that keeps using
// a thread past the lock it found it under pins it first, while still holding
// that lock, and unpins it when done; the reaper keeps a pinned corpse until
// the last pin is gone.

// The thread with id `tid`, pinned; the caller unpins it. Nil if there is none.
pub fn get_thread(tid int) &Thread {
	if tid <= 0 || tid >= max_pid {
		return unsafe { nil }
	}

	pid_lock.acquire()
	defer {
		pid_lock.release()
	}

	t := threads_by_tid[tid]
	if t != unsafe { nil } {
		pin_thread(t)
	}
	return t
}

// The first thread of `process`, which is the one signals aimed at the process
// as a whole wait on, pinned; the caller unpins it. Nil if it has none left.
pub fn get_main_thread(process &Process) &Thread {
	mut target := unsafe { process }
	target.threads_lock.acquire()
	defer {
		target.threads_lock.release()
	}

	if target.threads.len == 0 {
		return unsafe { nil }
	}
	t := target.threads[0]
	pin_thread(t)
	return t
}

// What a seccomp program sees as seccomp_data.arch.
pub const seccomp_audit_arch = audit_arch_aarch64

fn saved_context_in_kernel(t &Thread) bool {
	return t.gpr_state.pstate & 0xf != 0
}

// Accounting and scheduler timestamps share the architectural counter,
// independently of the wall clock epoch and its adjustment discipline.
pub fn cpu_time_now_ns() u64 {
	return timer.get_ns()
}
