@[has_globals]
module local

import x86.cpu

@[packed]
pub struct TSS {
pub mut:
	unused0 u32
	rsp0    u64
	rsp1    u64
	rsp2    u64
	unused1 u64
	ist1    u64
	ist2    u64
	ist3    u64
	ist4    u64
	ist5    u64
	ist6    u64
	ist7    u64
	unused2 u64
	unused3 u16
	iopb    u16
}

pub struct GPRState {
pub mut:
	ds     u64
	es     u64
	rax    u64
	rbx    u64
	rcx    u64
	rdx    u64
	rsi    u64
	rdi    u64
	rbp    u64
	r8     u64
	r9     u64
	r10    u64
	r11    u64
	r12    u64
	r13    u64
	r14    u64
	r15    u64
	err    u64
	rip    u64
	cs     u64
	rflags u64
	rsp    u64
	ss     u64
}

pub const abort_stack_size = 128

pub struct Local {
pub mut:
	cpu_number           u64
	zero                 u64
	tss                  TSS
	lapic_id             u32
	lapic_timer_freq     u64
	online               u64
	is_idle              bool
	last_run_queue_index int
	abort_stack          [abort_stack_size]u64
	aborted              bool
	// Which memory node this CPU belongs to. Zero on a machine with one node,
	// which is every machine until numa.attach_cpus() says otherwise.
	numa_node u32
	// The page fault stack (IST3) this CPU uses while it runs no thread, so
	// that it never points into the stack of one that has died.
	idle_pf_stack u64
	// Persistent CPU entry/idle stack, distinct from each thread's stack.
	idle_int_stack u64
	// A thread that has just left this CPU for good, whose stacks the
	// scheduler gives back once it is off them. See sched.dequeue_and_die().
	dying_thread voidptr
	// This CPU's GDT, x86.gdt's entry_count entries. Its own, as it holds
	// the TLS descriptors of the thread the CPU runs and the LDT of its
	// process.
	gdt [17]u64
	// The LDT loaded, a sched.Ldt, or nil, and the process whose thread the
	// CPU is running, or nil. See sched.load_process_ldt().
	ldt         voidptr
	ldt_process voidptr
	// Feature-gated speculation controls selected separately on each CPU.
	speculation_policy u64
	// Native maskable entries are tracked from CPU setup through every thunk
	// return or scheduler handoff. These never retain an interrupted Thread.
	maskable_irq_depth               u32
	maskable_irq_entries             u64
	maskable_irq_peak_depth          u32
	maskable_irq_user_entries        u64
	maskable_irq_scheduler_deferrals u64
	// Hardware direct-store bits sampled by this CPU before online publication.
	// Boot LinuxKPI intersects these immutable scalars across every online CPU;
	// an instruction test must remain valid after a task migrates.
	directstore_ecx u32
	// Opt-in compatibility policy samples, written before online publication.
	// Hardware SHSTK is distinct from configured shadow-stack services; LA57
	// records this CPU's installed CR4 mode rather than a capability bit.
	linuxkpi_shstk_supported bool
	linuxkpi_la57_active     bool
	// Zero is unresolved, one observed unaffected, two observed affected.
	// Only the owning CPU writes this, before its online acknowledgement.
	linuxkpi_l1tf_sample u32
	// Set by the owning CPU after it finds no eligible thread. A dispatch
	// consumes the marker exactly once, even if no hardware wait occurred.
	idle_dispatch_pending bool
}

__global (
	cpu_locals []&Local
)

pub fn current() &Local {
	ints := cpu.interrupt_state()
	if ints != false {
		panic('Attempted to get current CPU struct without disabling ints')
	}

	mut cpu_number := u64(0)
	asm volatile amd64 {
		mov cpu_number, gs:[0]
		; =r (cpu_number)
	}
	return cpu_locals[cpu_number]
}
