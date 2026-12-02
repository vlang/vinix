// SPDX-License-Identifier: GPL-2.0-or-later
@[has_globals]
module linuxkpi

import memory
import pci
import lib
import x86.cpu
import x86.cpu.local as cpulocal
import sched
import proc
import klock
import katomic
import x86.hpet as hpet_clock
import time

__global (
	preempt_depth     [256]u32
	preempt_pending   [256]bool
	preempt_deferrals [256]u64
	park_preempt_test [256]voidptr
	fpu_borrowed      [256]bool
)

fn may_preempt() bool {
	index := cpulocal.current().cpu_number
	if preempt_depth[index] != 0 {
		preempt_pending[index] = true
		preempt_deferrals[index]++
		return false
	}
	preempt_pending[index] = false
	return true
}

@[export: 'vinix_linuxkpi_preempt_disable']
fn preempt_disable() {
	ints := cpu.interrupt_toggle(false)
	index := cpulocal.current().cpu_number
	if preempt_depth[index] == u32(-1) {
		lib.kpanic(unsafe { nil }, c'linuxkpi: preemption depth overflow')
	}
	preempt_depth[index]++
	cpu.interrupt_toggle(ints)
}

@[export: 'vinix_linuxkpi_preempt_enable']
fn preempt_enable() {
	release_preemption(true)
}

@[export: 'vinix_linuxkpi_preempt_enable_no_resched']
fn preempt_enable_no_resched() {
	release_preemption(false)
}

fn release_preemption(allow_reschedule bool) {
	ints := cpu.interrupt_toggle(false)
	index := cpulocal.current().cpu_number
	if preempt_depth[index] == 0 {
		lib.kpanic(unsafe { nil }, c'linuxkpi: unbalanced preempt_enable')
	}
	preempt_depth[index]--
	reschedule := allow_reschedule && preempt_depth[index] == 0 && preempt_pending[index]
		&& ints && cpulocal.current().maskable_irq_depth == 0
	if reschedule {
		preempt_pending[index] = false
	}
	cpu.interrupt_toggle(ints)
	if reschedule {
		sched.reschedule()
	}
}

@[export: 'vinix_linuxkpi_preempt_count']
fn native_preempt_count() u32 {
	ints := cpu.interrupt_toggle(false)
	depth := preempt_depth[cpulocal.current().cpu_number]
	cpu.interrupt_toggle(ints)
	return depth
}

@[export: 'vinix_linuxkpi_cpu_id']
fn native_cpu_id() u32 {
	ints := cpu.interrupt_toggle(false)
	index := u32(cpulocal.current().cpu_number)
	cpu.interrupt_toggle(ints)
	return index
}

@[export: 'vinix_linuxkpi_preempt_check_resched']
fn preempt_check_resched() {
	ints := cpu.interrupt_toggle(false)
	index := cpulocal.current().cpu_number
	reschedule := ints && preempt_depth[index] == 0 && preempt_pending[index]
		&& cpulocal.current().maskable_irq_depth == 0
	if reschedule {
		preempt_pending[index] = false
	}
	cpu.interrupt_toggle(ints)
	if reschedule {
		sched.reschedule()
	}
}

fn C.vinix_linuxkpi_task_view(voidptr, voidptr, i32, i32, voidptr, u64, bool) voidptr
fn C.vinix_linuxkpi_task_selftest() i32

@[export: 'vinix_linuxkpi_current_task']
fn current_task() voidptr {
	mut t := proc.current_thread()
	if t == unsafe { nil } {
		lib.kpanic(unsafe { nil }, c'linuxkpi: current requested without a running thread')
	}
	name := t.comm
	exiting := katomic.load(&t.must_exit) || katomic.load(&t.exit_claimed) != 0
	return C.vinix_linuxkpi_task_view(voidptr(&t.linuxkpi_task[0]), voidptr(t), i32(t.tid),
		i32(t.process.pid), name.str, u64(name.len), exiting)
}

@[export: 'vinix_linuxkpi_task_signal_pending']
fn task_signal_pending(owner voidptr, fatal bool) bool {
	t := unsafe { &proc.Thread(owner) }
	// The current task owns its Process through this driver call. A retained
	// non-current task only pins Thread storage, so do not borrow its Process.
	pending := if voidptr(t) == voidptr(proc.current_thread()) { proc.pending_signals(t) }
		else { katomic.load(&t.pending_signals) }
	if katomic.load(&t.must_exit) || pending & (u64(1) << 8) != 0 {
		return true
	}
	return !fatal && pending & ~katomic.load(&t.masked_signals) != 0
}

@[export: 'vinix_linuxkpi_task_get']
fn task_get(owner voidptr) {
	proc.pin_thread(unsafe { &proc.Thread(owner) })
}

@[export: 'vinix_linuxkpi_task_put']
fn task_put(owner voidptr) {
	proc.unpin_thread(unsafe { &proc.Thread(owner) })
	// Last put must also collect when no subsequent thread exits.
	sched.reap_deferred()
}

@[export: 'vinix_linuxkpi_task_is_dead']
fn task_is_dead(owner voidptr) bool {
	t := unsafe { &proc.Thread(owner) }
	return katomic.load(&t.is_dead)
}

@[export: 'vinix_linuxkpi_task_queued']
fn task_queued(owner voidptr) bool {
	t := unsafe { &proc.Thread(owner) }
	return katomic.load(&t.is_in_queue)
}

// Self-test injection follows native signal publication/enqueue ordering.
@[export: 'vinix_linuxkpi_test_task_signal']
fn test_task_signal(owner voidptr, pending u64) {
	mut t := unsafe { &proc.Thread(owner) }
	katomic.store(mut &t.pending_signals, pending)
	if pending != 0 {
		sched.enqueue_thread(t, true)
	}
}

@[export: 'vinix_linuxkpi_task_enqueue']
fn task_enqueue(owner voidptr) bool {
	return sched.enqueue_thread(unsafe { &proc.Thread(owner) }, false)
}

@[export: 'vinix_linuxkpi_iowait_block']
fn iowait_block(owner voidptr) {
	sched.linuxkpi_iowait_block(unsafe { &proc.Thread(owner) })
}

@[export: 'vinix_linuxkpi_iowait_count']
fn iowait_count(index u32) u32 {
	return sched.linuxkpi_iowait_count(index)
}

@[export: 'vinix_linuxkpi_task_dequeue']
fn task_dequeue(owner voidptr) {
	assert owner == voidptr(proc.current_thread())
	sched.dequeue_thread(unsafe { &proc.Thread(owner) })
	index := cpulocal.current().cpu_number
	if park_preempt_test[index] == owner {
		park_preempt_test[index] = unsafe { nil }
		preempt_pending[index] = true
	}
}

// Exercise a reschedule during IRQ restoration after schedule() dequeues a
// task, before it reaches its explicit park call. Used only by native tests.
@[export: 'vinix_linuxkpi_test_park_preempt']
fn test_park_preempt() {
	ints := cpu.interrupt_toggle(false)
	park_preempt_test[cpulocal.current().cpu_number] = voidptr(proc.current_thread())
	cpu.interrupt_toggle(ints)
}

@[export: 'vinix_linuxkpi_test_worker_oom']
fn test_worker_oom(stage i32) {
	sched.test_kernel_thread_failure(int(stage))
}

@[export: 'vinix_linuxkpi_test_alloc_oom']
fn test_alloc_oom(remaining i32) {
	assert remaining >= -1
	mut caller := proc.current_thread()
	assert caller != unsafe { nil }
	caller.linuxkpi_alloc_fail_after = int(remaining)
}

@[export: 'vinix_linuxkpi_task_park']
fn task_park() {
	assert may_sleep()
	sched.yield(true)
}

@[export: 'vinix_linuxkpi_need_resched']
fn need_resched() bool {
	ints := cpu.interrupt_toggle(false)
	needed := preempt_pending[cpulocal.current().cpu_number]
	cpu.interrupt_toggle(ints)
	return needed
}

@[export: 'vinix_linuxkpi_cond_resched']
fn cond_resched() i32 {
	if !may_sleep() {
		return 0
	}
	// A voluntary yield is valid even when the timer already preempted us.
	// No preemption pin or IRQ-off section may cross this scheduling point.
	sched.reschedule()
	return 1
}

fn C.vinix_linuxkpi_selftest() int
fn C.vinix_linuxkpi_tigerlake_id(u16, u16, u32) bool

@[export: 'vinix_linuxkpi_alloc_pages']
fn alloc_pages(count u64, reclaim bool) voidptr {
	// Consume a one-shot failure on the constructing task. Other workers
	// cannot consume it, and preemption cannot change current during the read.
	ints := cpu.interrupt_toggle(false)
	mut caller := proc.current_thread()
	mut fail := false
	if caller != unsafe { nil } && caller.linuxkpi_alloc_fail_after >= 0 {
		if caller.linuxkpi_alloc_fail_after == 0 {
			caller.linuxkpi_alloc_fail_after = -1
			fail = true
		} else {
			caller.linuxkpi_alloc_fail_after--
		}
	}
	cpu.interrupt_toggle(ints)
	if fail {
		return unsafe { nil }
	}
	phys := if reclaim {
		memory.pmm_alloc_nozero_fallible(count)
	} else {
		memory.pmm_alloc_nozero_nowait(count)
	}
	if phys == unsafe { nil } {
		return unsafe { nil }
	}
	return voidptr(u64(phys) + higher_half)
}

@[export: 'vinix_linuxkpi_may_sleep']
fn may_sleep() bool {
	ints := cpu.interrupt_toggle(false)
	index := cpulocal.current().cpu_number
	allowed := ints && preempt_depth[index] == 0 && cpulocal.current().maskable_irq_depth == 0
	cpu.interrupt_toggle(ints)
	return allowed
}

@[export: 'vinix_linuxkpi_free_pages']
fn free_pages(base voidptr, count u64) {
	memory.pmm_free(voidptr(u64(base) - higher_half), count)
}

@[export: 'vinix_linuxkpi_page_size']
fn native_page_size() u64 {
	return page_size
}

@[export: 'vinix_linuxkpi_irq_save']
fn irq_save() u64 {
	return if cpu.interrupt_toggle(false) { u64(1) << 9 } else { u64(0) }
}

@[export: 'vinix_linuxkpi_irq_flags']
fn irq_flags() u64 {
	return if cpu.interrupt_state() { u64(1) << 9 } else { u64(0) }
}

@[export: 'vinix_linuxkpi_irq_restore']
fn irq_restore(flags u64) {
	index := cpulocal.current().cpu_number
	ints := flags & (u64(1) << 9) != 0
	reschedule := ints && preempt_depth[index] == 0 && preempt_pending[index]
		&& cpulocal.current().maskable_irq_depth == 0
	if reschedule {
		preempt_pending[index] = false
	}
	cpu.interrupt_toggle(ints)
	if reschedule {
		sched.reschedule()
	}
}

@[export: 'vinix_linuxkpi_spin_wait']
fn spin_wait() {
	// Locks with IRQs disabled must still answer pending TLB shootdowns.
	klock.spin_hint()
}

@[export: 'vinix_linuxkpi_bug']
fn bug(_file &char, _line int) {
	lib.kpanic(unsafe { nil }, c'Linux compatibility layer BUG')
}

@[export: 'vinix_linuxkpi_clock_ns']
fn clock_ns() u64 {
	return hpet_clock.nanoseconds()
}

@[export: 'vinix_linuxkpi_clock_resolution_ns']
fn clock_resolution_ns() u32 {
	return hpet_clock.resolution_nanoseconds()
}

fn C.vinix_linuxkpi_time_tick(u64)

fn tick_deadlines() {
	C.vinix_linuxkpi_time_tick(hpet_clock.nanoseconds())
}

@[export: 'vinix_linuxkpi_cpu_has']
fn cpu_has(feature u32) bool {
	if feature == 9 * 32 {
		// X86_FEATURE_FSGSBASE requires the kernel's CR4 enable, not only CPUID.
		return cpu.read_cr4() & (u64(1) << 16) != 0
	}
	if feature == feature_hw_shstk || feature == feature_active_la57 {
		return cpu_infrastructure_has(feature)
	}
	if feature / 32 == 16 { return directstore_has(feature) }
	if feature / 32 != 0 && feature / 32 != 4 {
		lib.kpanic(unsafe { nil }, c'linuxkpi: unsupported CPU feature word')
	}
	// Linux's feature word 0 is leaf 1 EDX; word 4 is leaf 1 ECX.
	ok, _, _, ecx, edx := cpu.cpuid(1, 0)
	if !ok {
		return false
	}
	bits := match feature / 32 {
		0 { edx }
		4 { ecx }
		else {
			lib.kpanic(unsafe { nil }, c'linuxkpi: unsupported CPU feature word')
			u32(0)
		}
	}
	return bits & (u32(1) << (feature % 32)) != 0
}

@[export: 'vinix_linuxkpi_fpu_begin']
fn fpu_begin() {
	preempt_disable()
	ints := cpu.interrupt_toggle(false)
	local := cpulocal.current()
	index := local.cpu_number
	borrower := proc.current_thread()
	if fpu_borrowed[index] || borrower == unsafe { nil }
		|| borrower.fpu_storage == unsafe { nil } {
		lib.kpanic(unsafe { nil }, c'linuxkpi: invalid kernel FPU borrow')
	}
	// The running thread already owns aligned XSAVE/FXSAVE storage. Keeping
	// preemption disabled pins that owner until all its registers are restored.
	fpu_borrowed[index] = true
	fpu_save(borrower.fpu_storage)
	cpu.interrupt_toggle(ints)
}

@[export: 'vinix_linuxkpi_fpu_end']
fn fpu_end() {
	ints := cpu.interrupt_toggle(false)
	local := cpulocal.current()
	index := local.cpu_number
	if !fpu_borrowed[index] {
		lib.kpanic(unsafe { nil }, c'linuxkpi: unbalanced kernel FPU end')
	}
	fpu_restore(proc.current_thread().fpu_storage)
	fpu_borrowed[index] = false
	cpu.interrupt_toggle(ints)
	preempt_enable()
}

fn C.i915_memcpy_init_early(voidptr)
fn C.vinix_linuxkpi_wc_selftest() int
fn C.vinix_linuxkpi_task_native_selftest() int
fn C.vinix_linuxkpi_sync_selftest() int
fn C.vinix_linuxkpi_sync_native_selftest() int
fn C.vinix_linuxkpi_time_selftest() int
fn C.vinix_linuxkpi_time_native_selftest() int
fn C.vinix_linuxkpi_usleep_native_selftest() int
fn C.vinix_linuxkpi_pci_config_native_selftest() int
fn C.vinix_linuxkpi_timer_bootstrap() int
fn C.vinix_linuxkpi_timer_selftest() int
fn C.vinix_linuxkpi_timer_native_selftest() int
fn C.vinix_linuxkpi_workqueue_native_selftest() int
fn C.vinix_linuxkpi_workqueue_bootstrap() int
fn C.vinix_linuxkpi_unbound_work_native_selftest() int
fn C.vinix_linuxkpi_bound_work_native_selftest() int
fn C.vinix_linuxkpi_worker_native_selftest() int
fn C.vinix_linuxkpi_delayed_work_native_selftest() int
fn C.vinix_linuxkpi_percpu_bootstrap(u32) int
fn C.vinix_linuxkpi_bitmap_runtime_selftest() int
fn C.srcu_init()
fn C.vinix_linuxkpi_srcu_native_selftest() int
fn C.vinix_linuxkpi_ww_mutex_native_selftest() int
fn C.wait_bit_init()
fn C.vinix_linuxkpi_wait_bit_native_selftest() int
fn C.vinix_linuxkpi_io_native_selftest() int
fn C.vinix_linuxkpi_cache_native_selftest() int
fn C.vinix_linuxkpi_seqcount_native_selftest() int
fn C.vinix_linuxkpi_printk_bootstrap_native_selftest() int
fn C.vinix_linuxkpi_printk_native_selftest() int
fn C.vinix_linuxkpi_i915_policy_native_selftest() int
fn C.vinix_linuxkpi_test_reap_quiescent() bool

// HPET advances while a remote emulated CPU is descheduled by the host.
// Allow retirement to finish under host contention without relaxing equality.
const selftest_reap_timeout_ns = u64(30000000000)

// join/TASK_DEAD can precede the final switch away and scheduler reaping.
// Taking a baseline immediately after warmup can count those dying stacks,
// then report a mismatch when the measured run returns more pages than that
// baseline. Require deferred frees to finish and a stable count across several
// scheduler ticks on all CPUs. Heavy host load can delay remote QEMU CPUs;
// the bounded wait changes no ownership and still requires exact page equality.
fn selftest_free_baseline() u64 {
	started := hpet_clock.nanoseconds()
	mut stable_since := started
	mut free := memory.free_bytes()
	for {
		sched.reap_deferred()
		sched.reschedule()
		now := hpet_clock.nanoseconds()
		next := memory.free_bytes()
		if next != free || !C.vinix_linuxkpi_test_reap_quiescent() {
			free = next
			stable_since = now
		}
		if now - stable_since >= 500000000 {
			return free
		}
		if now - started >= selftest_reap_timeout_ns {
			C.kprintf(c'linuxkpi: unsettled baseline free=%llu reaper_quiet=%u\n', free, u32(C.vinix_linuxkpi_test_reap_quiescent()))
			lib.kpanic(unsafe { nil }, c'Linux self-test free-page baseline did not settle')
		}
	}
	return free
}

pub fn initialise() {
	$if linuxkpi ? {
		initialise_cpu_features()
		initialise_cpu_infrastructure_features()
		initialise_cpu_bugs()
		initialise_cpu_masks()
		if !cpu_features_native_selftest() {
			lib.kpanic(unsafe { nil }, c'Linux CPU feature policy self-test failed')
		}
		C.kprintf(c'linuxkpi: common MOVDIR CPU feature policy, caller state and query lifetimes passed; no pages or heap objects retained\n')
		if !cpu_masks_native_selftest() {
			lib.kpanic(unsafe { nil }, c'Linux boot CPU mask self-test failed')
		}
		C.kprintf(c'linuxkpi: original boot CPU masks, compressed constant masks and query lifetimes passed; no pages or heap objects retained\n')
		initialise_pagefault_policy()
		sched.register_preemption_guard(voidptr(may_preempt))
		if C.vinix_linuxkpi_percpu_bootstrap(u32(cpu_locals.len)) != 0 {
			lib.kpanic(unsafe { nil }, c'Linux compatibility per-CPU initialization failed')
		}
		initialise_smp_calls()
		C.i915_memcpy_init_early(unsafe { nil })
		tick_deadlines()
		if !time.register_tick_hook(tick_deadlines) {
			lib.kpanic(unsafe { nil }, c'Linux compatibility timer hook registration failed')
		}
		if C.vinix_linuxkpi_timer_bootstrap() != 0 {
			lib.kpanic(unsafe { nil }, c'Linux compatibility timer worker initialization failed')
		}
		if C.vinix_linuxkpi_workqueue_bootstrap() != 0 {
			lib.kpanic(unsafe { nil }, c'Linux compatibility system queue initialization failed')
		}
		initialise_ordinary_rcu()
		initialise_irq_work()
		C.srcu_init()
		C.wait_bit_init()
		printk_bootstrap_result := C.vinix_linuxkpi_printk_bootstrap_native_selftest()
		if printk_bootstrap_result != 0 {
			C.kprintf(c'linuxkpi: logging bootstrap self-test condition=%d\n', -printk_bootstrap_result)
			lib.kpanic(unsafe { nil }, c'Linux logging worker initialization failed')
		}
		C.kprintf(c'linuxkpi: logging preboot capture, checked worker construction and reuse passed\n')
		before := memory.free_bytes()
		for _ in 0 .. 200 {
			if C.vinix_linuxkpi_selftest() != 0 || C.vinix_linuxkpi_task_selftest() != 0
				|| C.vinix_linuxkpi_sync_selftest() != 0 || C.vinix_linuxkpi_time_selftest() != 0
				|| C.vinix_linuxkpi_timer_selftest() != 0
				|| C.vinix_linuxkpi_i915_policy_native_selftest() != 0 {
				lib.kpanic(unsafe { nil }, c'Linux compatibility layer self-test failed')
			}
		}
		if memory.free_bytes() != before {
			lib.kpanic(unsafe { nil }, c'Linux compatibility layer self-test leaked pages')
		}
		C.kprintf(c'linuxkpi: 200 allocator, IRQ lock, Linux list/sort/rbtree self-tests passed; no pages retained\n')
		C.kprintf(c'linuxkpi: raw locks, bitmaps, byte order and bounded strings passed\n')
		C.kprintf(c'linuxkpi: Linux string matching, sysfs newlines and replacement passed; no pages retained\n')
		C.kprintf(c'linuxkpi: kernel integer and Boolean parsing, range errors and result ownership passed; no pages retained\n')
		C.kprintf(c'linuxkpi: borrowed string tokens, character search and whitespace trimming passed; no pages retained\n')
		if !const_string_native_selftest() {
			lib.kpanic(unsafe { nil }, c'Native constant string ownership self-test failed')
		}
		C.kprintf(c'linuxkpi: constant string ownership, native rodata bounds and checked duplication passed; no pages or heap objects retained\n')
		if !kasprintf_native_selftest() {
			lib.kpanic(unsafe { nil }, c'Native formatted allocation self-test failed')
		}
		C.kprintf(c'linuxkpi: formatted allocation, native variadic cursors and constant ownership passed; no pages or heap objects retained\n')
		C.kprintf(c'linuxkpi: original i915 timeout and DSC table helpers, Linux device encodings passed; no pages retained\n')
		if !uaccess_native_selftest() {
			lib.kpanic(unsafe { nil }, c'Linux user-copy remaining-count self-test failed')
		}
		C.kprintf(c'linuxkpi: exact user-copy prefixes, protection, demand faults and COW passed; no pages or heap objects retained\n')
		if !scalar_uaccess_native_selftest() {
			lib.kpanic(unsafe { nil }, c'Linux scalar user-read self-test failed')
		}
		C.kprintf(c'linuxkpi: scalar user reads, fault zeros and aligned coherence passed; no pages or heap objects retained\n')
		if !scalar_store_native_selftest() {
			lib.kpanic(unsafe { nil }, c'Linux scalar user-store self-test failed')
		}
		C.kprintf(c'linuxkpi: scalar user stores, fault prefixes, COW and aligned coherence passed; no pages or heap objects retained\n')
		if !pagefault_native_selftest() {
			lib.kpanic(unsafe { nil }, c'Linux task-local page-fault policy self-test failed')
		}
		C.kprintf(c'linuxkpi: task-local fault scopes, migration and resident-only user copies passed; no pages or heap objects retained\n')
		if !nocache_native_selftest() {
			lib.kpanic(unsafe { nil }, c'Linux resident non-temporal user-copy self-test failed')
		}
		C.kprintf(c'linuxkpi: resident non-temporal user copies, page prefixes and fences passed; no pages or heap objects retained\n')
		if !irq_context_native_selftest() {
			lib.kpanic(unsafe { nil }, c'Native maskable IRQ context self-test failed')
		}
		C.kprintf(c'linuxkpi: native maskable IRQ nesting, hardware deferral and task context passed; no pages or heap objects retained\n')
		if !smp_calls_native_selftest() {
			lib.kpanic(unsafe { nil }, c'Native SMP call self-test failed')
		}
		C.kprintf(c'linuxkpi: native SMP callbacks, hardware IRQ deferral, self-free and overlapping CSD reuse passed; no pages or heap objects retained\n')
		if !worker_irq_selftest() {
			lib.kpanic(unsafe { nil }, c'Native worker IRQ rejection self-test failed')
		}
		C.kprintf(c'linuxkpi: native worker binding rejects IRQ-enabled handlers and preserves borrowed task state; no pages or heap objects retained\n')
		if !rcu_native_selftest() {
			lib.kpanic(unsafe { nil }, c'Native ordinary RCU self-test failed')
		}
		C.kprintf(c'linuxkpi: ordinary RCU implicit readers, native IRQ returns, callback barriers and cookies passed; no pages or heap objects retained\n')
		if !rcufree_native_selftest() {
			lib.kpanic(unsafe { nil }, c'Native deferred RCU free self-test failed')
		}
		C.kprintf(c'linuxkpi: page-backed deferred RCU frees, mixed callback barriers and headless grace periods passed; no pages or heap objects retained\n')
		if !irq_work_native_selftest() {
			lib.kpanic(unsafe { nil }, c'Native IRQ work self-test failed')
		}
		C.kprintf(c'linuxkpi: native IRQ work, target interrupts, lazy ticks and concurrent callback synchronization passed; no pages or heap objects retained\n')
		if !dma_fence_native_selftest() {
			lib.kpanic(unsafe { nil }, c'Native DMA fence self-test failed')
		}
		C.kprintf(c'linuxkpi: DMA fence synchronization, callbacks, waits and deferred release passed; no pages or heap objects retained\n')
		if !fence_containers_native_selftest() {
			lib.kpanic(unsafe { nil }, c'Native DMA fence container self-test failed')
		}
		C.kprintf(c'linuxkpi: DMA fence arrays, chains, IRQ union reuse and deferred container release passed; no pages or heap objects retained\n')
		if !dma_resv_native_selftest() {
			lib.kpanic(unsafe { nil }, c'Native DMA reservation self-test failed')
		}
		C.kprintf(c'linuxkpi: DMA reservation ownership, tagged fences, RCU iteration and native waits passed; no pages or heap objects retained\n')
		if !i915_sw_fence_native_selftest() {
			lib.kpanic(unsafe { nil }, c'Native i915 software fence self-test failed')
		}
		C.kprintf(c'linuxkpi: unchanged i915 software fences, dependency graphs, DMA timeouts and reservation waits passed; no pages or heap objects retained\n')
		if !cpu_bugs_native_selftest() {
			lib.kpanic(unsafe { nil }, c'Native CPU bug query self-test failed')
		}
		C.kprintf(c'linuxkpi: original boot CPU L1TF classification, actual CPU samples and query lifetimes passed; no pages or heap objects retained\n')
		if !migration_native_selftest() {
			lib.kpanic(unsafe { nil }, c'Native migration pin self-test failed')
		}
		C.kprintf(c'linuxkpi: task-owned migration pins, sleeping affinity overrides and deferred release passed; no pages or heap objects retained\n')
		if !work_irq_native_selftest() {
			lib.kpanic(unsafe { nil }, c'Native workqueue IRQ identity self-test failed')
		}
		C.kprintf(c'linuxkpi: real IRQ work identity, drain rejection and ordinary callback chaining passed; no pages or heap objects retained\n')
		for _ in 0 .. 3 {
			if C.vinix_linuxkpi_bitmap_runtime_selftest() != 0 {
				lib.kpanic(unsafe { nil }, c'Linux multiword bitmap self-test failed')
			}
		}
		bitmap_before := selftest_free_baseline()
		for _ in 0 .. 200 {
			if C.vinix_linuxkpi_bitmap_runtime_selftest() != 0 {
				lib.kpanic(unsafe { nil }, c'Linux multiword bitmap self-test failed')
			}
		}
		if memory.free_bytes() != bitmap_before {
			lib.kpanic(unsafe { nil }, c'Linux multiword bitmap self-test retained native pages')
		}
		C.kprintf(c'linuxkpi: 200 multiword bitmap operations, conversion and allocation tests passed; no pages retained\n')
		C.kprintf(c'linuxkpi: static and dynamic per-CPU isolation passed on %u CPUs\n',
			u32(cpu_locals.len))
		C.kprintf(c'linuxkpi: current task identity and guarded voluntary rescheduling passed\n')
		// A stack-only probe exercises the native counters without retaining a
		// real saturated Thread. Never publish this object to the scheduler.
		mut ref_probe := proc.Thread{}
		proc.pin_thread(unsafe { &ref_probe })
		if ref_probe.pins != 1 {
			lib.kpanic(unsafe { nil }, c'Native thread reference acquire failed')
		}
		proc.unpin_thread(unsafe { &ref_probe })
		if ref_probe.pins != 0 {
			lib.kpanic(unsafe { nil }, c'Native thread reference release failed')
		}
		ref_probe.pins = 0x7ffffffe
		proc.pin_thread(unsafe { &ref_probe })
		proc.pin_thread(unsafe { &ref_probe })
		proc.unpin_thread(unsafe { &ref_probe })
		if ref_probe.pins != 0x7fffffff {
			lib.kpanic(unsafe { nil }, c'Native thread references did not saturate')
		}
		// Warm the native Thread slab on the CPUs used by the worker test.
		for _ in 0 .. 3 {
			if C.vinix_linuxkpi_task_native_selftest() != 0 {
				lib.kpanic(unsafe { nil }, c'Linux task wait/reference self-test failed')
			}
		}
		task_before := selftest_free_baseline()
		if C.vinix_linuxkpi_task_native_selftest() != 0 {
			lib.kpanic(unsafe { nil }, c'Linux task wait/reference self-test failed')
		}
		// join publishes its result before the target finishes switching away.
		// Give that final scheduler reaper a chance to finish on another CPU.
		reap_start := hpet_clock.nanoseconds()
		for memory.free_bytes() != task_before && hpet_clock.nanoseconds() - reap_start < 1000000000 {
			sched.reap_deferred()
			sched.reschedule()
		}
		if memory.free_bytes() != task_before {
			C.kprintf(c'linuxkpi: task free-byte baseline=%llu after=%llu\n', task_before, memory.free_bytes())
			lib.kpanic(unsafe { nil }, c'Linux task self-test retained native pages')
		}
		C.kprintf(c'linuxkpi: blocking wakeups, join/detach and 70 retained exited tasks passed; no pages retained\n')
		for _ in 0 .. 3 {
			if C.vinix_linuxkpi_sync_native_selftest() != 0 {
				lib.kpanic(unsafe { nil }, c'Linux synchronization self-test failed')
			}
		}
		sync_before := selftest_free_baseline()
		if C.vinix_linuxkpi_sync_native_selftest() != 0 {
			lib.kpanic(unsafe { nil }, c'Linux synchronization self-test failed')
		}
		sync_reap_start := hpet_clock.nanoseconds()
		for memory.free_bytes() != sync_before && hpet_clock.nanoseconds() - sync_reap_start < selftest_reap_timeout_ns {
			sched.reap_deferred()
			sched.reschedule()
		}
		if memory.free_bytes() != sync_before {
			C.kprintf(c'linuxkpi: sync free-byte baseline=%llu after=%llu\n', sync_before, memory.free_bytes())
			lib.kpanic(unsafe { nil }, c'Linux synchronization self-test retained native pages')
		}
		C.kprintf(c'linuxkpi: sleeping mutexes, wait queues and completions passed on 4 workers; no pages retained\n')
		if !rwsem_native_selftest() {
			lib.kpanic(unsafe { nil }, c'Native reader/writer semaphore self-test failed')
		}
		C.kprintf(c'linuxkpi: sleeping reader/writer semaphores, reader phases, signal cancellation and native handoff lifetimes passed; no pages or heap objects retained\n')
		for _ in 0 .. 3 {
			if C.vinix_linuxkpi_time_native_selftest() != 0 {
				lib.kpanic(unsafe { nil }, c'Linux timed-wait self-test failed')
			}
		}
		time_before := selftest_free_baseline()
		if C.vinix_linuxkpi_time_native_selftest() != 0 {
			lib.kpanic(unsafe { nil }, c'Linux timed-wait self-test failed')
		}
		time_reap_start := hpet_clock.nanoseconds()
		for memory.free_bytes() != time_before && hpet_clock.nanoseconds() - time_reap_start < selftest_reap_timeout_ns {
			sched.reap_deferred()
			sched.reschedule()
		}
		if memory.free_bytes() != time_before {
			C.kprintf(c'linuxkpi: time free-byte baseline=%llu after=%llu\n', time_before, memory.free_bytes())
			lib.kpanic(unsafe { nil }, c'Linux timed-wait self-test retained native pages')
		}
		C.kprintf(c'linuxkpi: monotonic clocks and timed task/queue/completion waits passed on 4 workers; no pages retained\n')
		for _ in 0 .. 3 {
			if C.vinix_linuxkpi_usleep_native_selftest() != 0 {
				lib.kpanic(unsafe { nil }, c'Linux minimum-duration sleep self-test failed')
			}
		}
		usleep_before := selftest_free_baseline()
		if C.vinix_linuxkpi_usleep_native_selftest() != 0 {
			lib.kpanic(unsafe { nil }, c'Linux minimum-duration sleep self-test failed')
		}
		if memory.free_bytes() != usleep_before {
			C.kprintf(c'linuxkpi: usleep free-byte baseline=%llu after=%llu\n', usleep_before, memory.free_bytes())
			lib.kpanic(unsafe { nil }, c'Linux minimum-duration sleep self-test retained native pages')
		}
		C.kprintf(c'linuxkpi: minimum-duration sleeps, fixed deadlines, early wakes and worker rollback passed; no pages retained\n')
		for _ in 0 .. 3 {
			if C.vinix_linuxkpi_pci_config_native_selftest() != 0 {
				lib.kpanic(unsafe { nil }, c'Native PCI configuration self-test failed')
			}
		}
		pci_before := selftest_free_baseline()
		if C.vinix_linuxkpi_pci_config_native_selftest() != 0 {
			lib.kpanic(unsafe { nil }, c'Native PCI configuration self-test failed')
		}
		if memory.free_bytes() != pci_before {
			C.kprintf(c'linuxkpi: PCI free-byte baseline=%llu after=%llu\n', pci_before, memory.free_bytes())
			lib.kpanic(unsafe { nil }, c'Native PCI configuration self-test retained pages')
		}
		C.kprintf(c'linuxkpi: shared PCI config transactions, actual device widths, bounds and worker rollback passed; no pages retained\n')
		for _ in 0 .. 3 {
			if C.vinix_linuxkpi_timer_native_selftest() != 0 {
				lib.kpanic(unsafe { nil }, c'Linux timer callback self-test failed')
			}
		}
		timer_before := selftest_free_baseline()
		if C.vinix_linuxkpi_timer_native_selftest() != 0 {
			lib.kpanic(unsafe { nil }, c'Linux timer callback self-test failed')
		}
		timer_reap_start := hpet_clock.nanoseconds()
		for memory.free_bytes() != timer_before && hpet_clock.nanoseconds() - timer_reap_start < selftest_reap_timeout_ns {
			sched.reap_deferred()
			sched.reschedule()
		}
		if memory.free_bytes() != timer_before {
			C.kprintf(c'linuxkpi: timer free-byte baseline=%llu after=%llu\n', timer_before, memory.free_bytes())
			lib.kpanic(unsafe { nil }, c'Linux timer callback self-test retained native pages')
		}
		C.kprintf(c'linuxkpi: timer callbacks, IRQSAFE, self-rearm and synchronous shutdown passed on 4 workers; no pages retained\n')
		for _ in 0 .. 3 {
			if C.vinix_linuxkpi_workqueue_native_selftest() != 0 {
				lib.kpanic(unsafe { nil }, c'Linux ordered workqueue self-test failed')
			}
		}
		work_before := selftest_free_baseline()
		if C.vinix_linuxkpi_workqueue_native_selftest() != 0 {
			lib.kpanic(unsafe { nil }, c'Linux ordered workqueue self-test failed')
		}
		work_reap_start := hpet_clock.nanoseconds()
		for memory.free_bytes() != work_before && hpet_clock.nanoseconds() - work_reap_start < selftest_reap_timeout_ns {
			sched.reap_deferred()
			sched.reschedule()
		}
		if memory.free_bytes() != work_before {
			C.kprintf(c'linuxkpi: work free-byte baseline=%llu after=%llu\n', work_before, memory.free_bytes())
			lib.kpanic(unsafe { nil }, c'Linux ordered workqueue self-test retained native pages')
		}
		C.kprintf(c'linuxkpi: ordered workqueues, sleeping callbacks, cancellation, flush and teardown passed on 4 workers; no pages retained\n')
		for _ in 0 .. 3 {
			if C.vinix_linuxkpi_delayed_work_native_selftest() != 0 {
				lib.kpanic(unsafe { nil }, c'Linux delayed work self-test failed')
			}
		}
		delayed_before := selftest_free_baseline()
		if C.vinix_linuxkpi_delayed_work_native_selftest() != 0 {
			lib.kpanic(unsafe { nil }, c'Linux delayed work self-test failed')
		}
		delayed_reap_start := hpet_clock.nanoseconds()
		for memory.free_bytes() != delayed_before && hpet_clock.nanoseconds() - delayed_reap_start < selftest_reap_timeout_ns {
			sched.reap_deferred()
			sched.reschedule()
		}
		if memory.free_bytes() != delayed_before {
			C.kprintf(c'linuxkpi: delayed work free-byte baseline=%llu after=%llu\n', delayed_before, memory.free_bytes())
			lib.kpanic(unsafe { nil }, c'Linux delayed work self-test retained native pages')
		}
		C.kprintf(c'linuxkpi: delayed work timers, modification, cancellation, flush and self-free callbacks passed on 4 workers; no pages retained\n')
		for _ in 0 .. 3 {
			if C.vinix_linuxkpi_unbound_work_native_selftest() != 0 {
				lib.kpanic(unsafe { nil }, c'Linux concurrent unbound work self-test failed')
			}
		}
		unbound_before := selftest_free_baseline()
		if C.vinix_linuxkpi_unbound_work_native_selftest() != 0 {
			lib.kpanic(unsafe { nil }, c'Linux concurrent unbound work self-test failed')
		}
		unbound_reap_start := hpet_clock.nanoseconds()
		for memory.free_bytes() != unbound_before && hpet_clock.nanoseconds() - unbound_reap_start < selftest_reap_timeout_ns {
			sched.reap_deferred()
			sched.reschedule()
		}
		if memory.free_bytes() != unbound_before {
			C.kprintf(c'linuxkpi: unbound work free-byte baseline=%llu after=%llu\n', unbound_before, memory.free_bytes())
			lib.kpanic(unsafe { nil }, c'Linux concurrent unbound work self-test retained native pages')
		}
		C.kprintf(c'linuxkpi: concurrent unbound workqueues, active limits, system_unbound_wq and teardown passed; no pages retained\n')
		for _ in 0 .. 3 {
			if C.vinix_linuxkpi_bound_work_native_selftest() != 0 {
				lib.kpanic(unsafe { nil }, c'Linux bound and priority work self-test failed')
			}
		}
		bound_before := selftest_free_baseline()
		if C.vinix_linuxkpi_bound_work_native_selftest() != 0 {
			lib.kpanic(unsafe { nil }, c'Linux bound and priority work self-test failed')
		}
		bound_reap_start := hpet_clock.nanoseconds()
		for memory.free_bytes() != bound_before && hpet_clock.nanoseconds() - bound_reap_start < selftest_reap_timeout_ns {
			sched.reap_deferred()
			sched.reschedule()
		}
		if memory.free_bytes() != bound_before {
			C.kprintf(c'linuxkpi: bound work free-byte baseline=%llu after=%llu\n', bound_before, memory.free_bytes())
			lib.kpanic(unsafe { nil }, c'Linux bound and priority work self-test retained native pages')
		}
		C.kprintf(c'linuxkpi: bound CPU routing, runnable concurrency, per-CPU active limits, priority and system queues passed; no pages retained\n')
		for _ in 0 .. 3 {
			if C.vinix_linuxkpi_worker_native_selftest() != 0 {
				lib.kpanic(unsafe { nil }, c'Linux native worker failure self-test failed')
			}
		}
		worker_before := selftest_free_baseline()
		if C.vinix_linuxkpi_worker_native_selftest() != 0 {
			lib.kpanic(unsafe { nil }, c'Linux native worker failure self-test failed')
		}
		worker_reap_start := hpet_clock.nanoseconds()
		for memory.free_bytes() != worker_before && hpet_clock.nanoseconds() - worker_reap_start < selftest_reap_timeout_ns {
			sched.reap_deferred()
			sched.reschedule()
		}
		if memory.free_bytes() != worker_before {
			C.kprintf(c'linuxkpi: worker free-byte baseline=%llu after=%llu\n', worker_before, memory.free_bytes())
			lib.kpanic(unsafe { nil }, c'Linux native worker failure self-test retained native pages')
		}
		C.kprintf(c'linuxkpi: native worker allocation rollback, affinity validation and isolated nice weights passed; no pages retained\n')
		for _ in 0 .. 3 {
			if C.vinix_linuxkpi_srcu_native_selftest() != 0 {
				lib.kpanic(unsafe { nil }, c'Linux SRCU self-test failed')
			}
		}
		srcu_before := selftest_free_baseline()
		if C.vinix_linuxkpi_srcu_native_selftest() != 0 {
			lib.kpanic(unsafe { nil }, c'Linux SRCU self-test failed')
		}
		srcu_reap_start := hpet_clock.nanoseconds()
		for memory.free_bytes() != srcu_before && hpet_clock.nanoseconds() - srcu_reap_start < selftest_reap_timeout_ns {
			sched.reap_deferred()
			sched.reschedule()
		}
		if memory.free_bytes() != srcu_before {
			C.kprintf(c'linuxkpi: SRCU free-byte baseline=%llu after=%llu\n', srcu_before, memory.free_bytes())
			lib.kpanic(unsafe { nil }, c'Linux SRCU self-test retained native pages')
		}
		C.kprintf(c'linuxkpi: SRCU sleeping and migrated readers, grace periods, callback barriers and teardown passed; no pages retained\n')
		for _ in 0 .. 3 {
			if C.vinix_linuxkpi_ww_mutex_native_selftest() != 0 {
				lib.kpanic(unsafe { nil }, c'Linux wound/wait mutex self-test failed')
			}
		}
		ww_before := selftest_free_baseline()
		if C.vinix_linuxkpi_ww_mutex_native_selftest() != 0 {
			lib.kpanic(unsafe { nil }, c'Linux wound/wait mutex self-test failed')
		}
		ww_reap_start := hpet_clock.nanoseconds()
		for memory.free_bytes() != ww_before && hpet_clock.nanoseconds() - ww_reap_start < selftest_reap_timeout_ns {
			sched.reap_deferred()
			sched.reschedule()
		}
		if memory.free_bytes() != ww_before {
			C.kprintf(c'linuxkpi: wound/wait free-byte baseline=%llu after=%llu\n', ww_before, memory.free_bytes())
			lib.kpanic(unsafe { nil }, c'Linux wound/wait mutex self-test retained native pages')
		}
		C.kprintf(c'linuxkpi: wound/wait mutexes, Wait-Die backoff, stamped slow retry and signal cancellation passed; no pages retained\n')
		for _ in 0 .. 3 {
			if C.vinix_linuxkpi_wait_bit_native_selftest() != 0 {
				lib.kpanic(unsafe { nil }, c'Linux bit/variable wait self-test failed')
			}
		}
		bit_before := selftest_free_baseline()
		if C.vinix_linuxkpi_wait_bit_native_selftest() != 0 {
			lib.kpanic(unsafe { nil }, c'Linux bit/variable wait self-test failed')
		}
		bit_reap_start := hpet_clock.nanoseconds()
		for memory.free_bytes() != bit_before && hpet_clock.nanoseconds() - bit_reap_start < selftest_reap_timeout_ns {
			sched.reap_deferred()
			sched.reschedule()
		}
		if memory.free_bytes() != bit_before {
			C.kprintf(c'linuxkpi: bit/variable wait free-byte baseline=%llu after=%llu\n', bit_before, memory.free_bytes())
			lib.kpanic(unsafe { nil }, c'Linux bit/variable wait self-test retained native pages')
		}
		C.kprintf(c'linuxkpi: keyed bit/variable waits, exclusive locks, deadlines and signal cancellation passed; no pages retained\n')
		for _ in 0 .. 3 {
			if C.vinix_linuxkpi_io_native_selftest() != 0 {
				lib.kpanic(unsafe { nil }, c'Linux I/O wait self-test failed')
			}
		}
		io_before := selftest_free_baseline()
		if C.vinix_linuxkpi_io_native_selftest() != 0 {
			lib.kpanic(unsafe { nil }, c'Linux I/O wait self-test failed')
		}
		io_reap_start := hpet_clock.nanoseconds()
		for memory.free_bytes() != io_before && hpet_clock.nanoseconds() - io_reap_start < selftest_reap_timeout_ns {
			sched.reap_deferred()
			sched.reschedule()
		}
		if memory.free_bytes() != io_before {
			C.kprintf(c'linuxkpi: I/O wait free-byte baseline=%llu after=%llu\n', io_before, memory.free_bytes())
			lib.kpanic(unsafe { nil }, c'Linux I/O wait self-test retained native pages')
		}
		C.kprintf(c'linuxkpi: I/O wait scopes, CPU accounting, migration, deadlines and exit cleanup passed; no pages retained\n')
		C.kprintf(c'linuxkpi: I/O mutex scopes, FIFO handoffs and blocked CPU accounting passed; no pages retained\n')
		for _ in 0 .. 3 {
			if C.vinix_linuxkpi_cache_native_selftest() != 0 {
				lib.kpanic(unsafe { nil }, c'Linux object cache self-test failed')
			}
		}
		cache_before := selftest_free_baseline()
		if C.vinix_linuxkpi_cache_native_selftest() != 0 {
			lib.kpanic(unsafe { nil }, c'Linux object cache self-test failed')
		}
		cache_reap_start := hpet_clock.nanoseconds()
		for memory.free_bytes() != cache_before && hpet_clock.nanoseconds() - cache_reap_start < selftest_reap_timeout_ns {
			sched.reap_deferred()
			sched.reschedule()
		}
		if memory.free_bytes() != cache_before {
			C.kprintf(c'linuxkpi: object cache free-byte baseline=%llu after=%llu\n', cache_before, memory.free_bytes())
			lib.kpanic(unsafe { nil }, c'Linux object cache self-test retained native pages')
		}
		C.kprintf(c'linuxkpi: packed object caches, constructors, atomic allocation, shrink and teardown passed on 4 workers; no pages retained\n')
		for _ in 0 .. 3 {
			if C.vinix_linuxkpi_seqcount_native_selftest() != 0 {
				lib.kpanic(unsafe { nil }, c'Linux sequence counter self-test failed')
			}
		}
		seqcount_before := selftest_free_baseline()
		if C.vinix_linuxkpi_seqcount_native_selftest() != 0 {
			lib.kpanic(unsafe { nil }, c'Linux sequence counter self-test failed')
		}
		seqcount_reap_start := hpet_clock.nanoseconds()
		for memory.free_bytes() != seqcount_before && hpet_clock.nanoseconds() - seqcount_reap_start < selftest_reap_timeout_ns {
			sched.reap_deferred()
			sched.reschedule()
		}
		if memory.free_bytes() != seqcount_before {
			C.kprintf(c'linuxkpi: sequence counter free-byte baseline=%llu after=%llu\n', seqcount_before, memory.free_bytes())
			lib.kpanic(unsafe { nil }, c'Linux sequence counter self-test retained native pages')
		}
		C.kprintf(c'linuxkpi: upstream sequence counters, native writer locks, retry and latch snapshots passed on 4 workers; no pages retained\n')
		for _ in 0 .. 3 {
			if C.vinix_linuxkpi_printk_native_selftest() != 0 {
				lib.kpanic(unsafe { nil }, c'Linux logging self-test failed')
			}
		}
		printk_before := selftest_free_baseline()
		if C.vinix_linuxkpi_printk_native_selftest() != 0 {
			lib.kpanic(unsafe { nil }, c'Linux logging self-test failed')
		}
		printk_reap_start := hpet_clock.nanoseconds()
		for memory.free_bytes() != printk_before && hpet_clock.nanoseconds() - printk_reap_start < selftest_reap_timeout_ns {
			sched.reap_deferred()
			sched.reschedule()
		}
		if memory.free_bytes() != printk_before {
			C.kprintf(c'linuxkpi: logging free-byte baseline=%llu after=%llu\n', printk_before, memory.free_bytes())
			lib.kpanic(unsafe { nil }, c'Linux logging self-test retained native pages')
		}
		C.kprintf(c'linuxkpi: owned printk records, Linux formatting, IRQ capture, overflow and flush snapshots passed on 4 workers; no pages retained\n')
		// Exercise a real scheduler interrupt with preemption disabled and
		// IRQs still enabled, rather than relying only on host lock tests.
		preempt_disable()
		ints := cpu.interrupt_toggle(false)
		index := cpulocal.current().cpu_number
		deferred_before := preempt_deferrals[index]
		cpu.interrupt_toggle(ints)
		start := hpet_clock.nanoseconds()
		for hpet_clock.nanoseconds() - start < 20000000 {
			klock.spin_hint()
		}
		cpu.interrupt_toggle(false)
		deferred := preempt_deferrals[index] > deferred_before
		preempt_enable_no_resched()
		fold_reschedule()
		no_resched_balanced := preempt_depth[index] == 0 && preempt_pending[index]
		if !no_resched_balanced {
			lib.kpanic(unsafe { nil }, c'Linux compatibility no-resched lost pending preemption')
		}
		irq_restore(if ints { u64(1) << 9 } else { u64(0) })
		if !deferred {
			lib.kpanic(unsafe { nil }, c'Linux compatibility preemption guard was not exercised')
		}
		C.kprintf(c'linuxkpi: scheduler deferred preemption while IRQs stayed enabled\n')
		C.kprintf(c'linuxkpi: no-resched preserved pending preemption\n')
		if C.vinix_linuxkpi_wc_selftest() != 0 {
			lib.kpanic(unsafe { nil }, c'Linux i915 WC copy or FPU preservation failed')
		}
		dev := pci.get_device_by_vendor(0x8086, 0x9a49, 0) or { return }
		class_code := (u32(dev.class) << 16) | (u32(dev.subclass) << 8) | u32(dev.prog_if)
		if C.vinix_linuxkpi_tigerlake_id(dev.vendor_id, dev.device_id, class_code) {
			C.kprintf(c'linuxkpi: Tiger Lake 8086:9a49 found at %02llx:%02llx.%llx; i915 compatibility incomplete, driver not bound\n',
				u64(dev.bus), u64(dev.slot), u64(dev.function))
		}
	}
}
