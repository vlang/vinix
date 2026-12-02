@[has_globals]
module exception

import aarch64.cpu
import aarch64.cpu.local as cpulocal
import aarch64.uart
import klock
import lib
import memory
import memory.mmap
import proc
import term
import userland

fn C.exception_vectors()
fn C.vinix_mmio_read8(voidptr) u8
fn C.vinix_mmio_read16(voidptr) u16
fn C.vinix_mmio_read32(voidptr) u32
fn C.sc_dump_ring()

// Dedicated stacks for exceptions taken while a CPU runs on SP_EL0. When a
// fault is taken to EL1 the CPU switches to SP_EL1; Limine never set it, so it
// would be garbage. 32 KiB is enough for the deep fault dump.
//
// One per CPU: a secondary CPU is on SP_EL0 from the moment Limine releases it
// until the scheduler gives it a thread, and two CPUs reporting a fault on one
// shared stack would each overwrite the other's frame.
pub const max_exception_stacks = 8

const exception_stack_size = 32768

const max_refused_reads = 4096

__global (
	exception_stacks [max_exception_stacks][exception_stack_size]u8
	guarded_exception_tops [256]u64
	emergency_stack_tops [256]u64
	// Static line buffer for the fatal report. The report must not allocate:
	// a fault inside the allocator (or on memory it relies on) would otherwise
	// re-fault while being reported, recursing into silence. That is exactly
	// what happened on the M1 when the PMM bitmap was left unmapped.
	fatal_line     [256]u8
	fatal_line_len = int(0)
	fatal_to_log   = false
	// How many SErrors taken in the kernel are only reported (vinix.serror=report).
	serrors_left   = int(0)
	// And how many reads of device registers that were refused get all ones.
	refused_reads_left = int(0)
	// The report is built in the static buffers above and printed a field at a
	// time, so two CPUs faulting together would interleave into one unreadable
	// line. Serialize the whole dump; a CPU that faulted can afford to wait for
	// another CPU that faulted.
	fatal_report_lock klock.Lock
)

fn fatal_put_str(s string) {
	for i := 0; i < s.len; i++ {
		if fatal_line_len < 255 {
			fatal_line[fatal_line_len] = s[i]
			fatal_line_len++
		}
	}
}

// A fatal report goes straight to the screen. One the kernel lives on after goes
// the way of every other line, into the boot log too.
fn fatal_flush() {
	if fatal_to_log {
		print(unsafe { tos(&fatal_line[0], fatal_line_len) })
	} else {
		term.print(voidptr(&fatal_line[0]), u64(fatal_line_len))
	}
}

fn fatal_put_hex(v u64) {
	digits := '0123456789abcdef'
	if v == 0 {
		fatal_put_str('0')
		return
	}
	mut tmp := [16]u8{}
	mut i := 16
	mut x := v
	for x > 0 && i > 0 {
		i--
		tmp[i] = digits[x & 0xf]
		x >>= 4
	}
	for j := i; j < 16; j++ {
		if fatal_line_len < 255 {
			fatal_line[fatal_line_len] = tmp[j]
			fatal_line_len++
		}
	}
}

// Framebuffer-visible fatal report built in a static buffer, no heap.
fn emit_fatal_line(ec u64, esr u64, far u64, gpr_state &cpulocal.GPRState) {
	fatal_line_len = 0
	fatal_put_str('\n*** FATAL EXCEPTION ec=0x')
	fatal_put_hex(ec)
	fatal_put_str(' esr=0x')
	fatal_put_hex(esr)
	fatal_put_str(' far=0x')
	fatal_put_hex(far)
	fatal_put_str(' pc=0x')
	fatal_put_hex(gpr_state.pc)
	fatal_put_str(' lr=0x')
	fatal_put_hex(gpr_state.x30)
	fatal_put_str(' sp=0x')
	fatal_put_hex(gpr_state.sp)
	fatal_put_str(' pstate=0x')
	fatal_put_hex(gpr_state.pstate)
	fatal_put_str(' el=0x')
	fatal_put_hex(cpu.read_currentel())
	fatal_put_str(' ***\n')
	fatal_flush()
	emit_fatal_origin(gpr_state)
}

// Where the exception came from, which its pc does not tell of an SError: that one
// arrives some time after the access at fault, and often only when a lock lets
// interrupts in again. An Apple CPU up to the M3 recorded the address; and whoever
// called the code that was interrupted may have made the access.
fn emit_fatal_origin(gpr_state &cpulocal.GPRState) {
	errors := cpu.apple_errors()
	if errors.valid {
		fatal_line_len = 0
		fatal_put_str('*** cpu ')
		fatal_put_hex(cpu.read_tpidr_el1())
		fatal_put_str(if errors.performance { 'P' } else { 'E' })
		fatal_put_str(' l2c status=0x')
		fatal_put_hex(errors.l2c_status)
		fatal_put_str(' address=0x')
		fatal_put_hex(errors.l2c_address)
		fatal_put_str(' info=0x')
		fatal_put_hex(errors.l2c_info)
		fatal_put_str(' lsu=0x')
		fatal_put_hex(errors.lsu)
		fatal_put_str(' fed=0x')
		fatal_put_hex(errors.fed)
		fatal_put_str(' mmu=0x')
		fatal_put_hex(errors.mmu)
		fatal_put_str(' ***\n')
		fatal_flush()
	}
	// The kernel keeps frame pointers. Frames lie upwards on one stack; whatever
	// does not is not followed.
	mut frame := gpr_state.x29
	mut low := gpr_state.sp
	fatal_line_len = 0
	fatal_put_str('*** called from')
	for _ in 0 .. 10 {
		if frame & 15 != 0 || frame < low || frame - low > 0x10000 || low < 0xffff000000000000 {
			break
		}
		back := unsafe { *&u64(frame + 8) }
		fatal_put_str(' 0x')
		fatal_put_hex(back)
		low = frame + 16
		frame = unsafe { *&u64(frame) }
	}
	fatal_put_str(' ***\n')
	fatal_flush()
}

pub fn initialise() {
	// Establish the permanent scratch pointer before installing vectors.
	cpu.write_tpidr_el1(0)
	irq_dispatch_fn = default_irq_dispatch
	cpu.write_vbar_el1(u64(voidptr(C.exception_vectors)))
	cpu.isb()

	install_exception_stack(0)
}

// The per-CPU half of exception setup, for a secondary CPU that Limine released
// straight into the kernel and which therefore never ran initialise().
pub fn initialise_secondary(cpu_number u64) {
	cpu.write_vbar_el1(u64(voidptr(C.exception_vectors)))
	cpu.isb()
	install_exception_stack(cpu_number)
}

// Give SP_EL1 a real stack so a Current-EL/SP_EL0 fault (anything before this
// CPU is running a thread, which is at EL1t) reaches the handler instead of
// faulting again on an uninitialised stack. 16-byte aligned per the ABI.
fn install_exception_stack(cpu_number u64) {
	// A CPU past the table shares the last stack. It is the reporting path for a
	// fault that is already fatal, so sharing is better than no stack at all.
	mut index := cpu_number
	if index >= max_exception_stacks {
		index = max_exception_stacks - 1
	}
	mut sp_top := u64(voidptr(&exception_stacks[index][0])) + u64(exception_stack_size)
	sp_top &= ~u64(0xf)
	cpu.set_sp_el1(sp_top)
	cpu.isb()
}

// Early Limine entry precedes page tables. Once they are active, replace the
// bootstrap fallback with a private guarded exception stack on every CPU.
pub fn install_guarded_stack(cpu_number u64) {
	// This boot-only handoff may update the inactive SP_EL1 while running
	// at EL1t/EL2t; the leaf helper deliberately leaves SPSel at zero.
	if cpu.read_stack_selector() != 0 { panic('Guarded exception setup requires inactive SP_EL1') }
	if cpu_number >= 256 { panic('Too many CPUs for private exception stacks') }
	if guarded_exception_tops[cpu_number] == 0 {
		base := memory.kernel_stack_alloc(exception_stack_size)
		if base == unsafe { nil } { panic('Cannot allocate guarded exception stack') }
		guarded_exception_tops[cpu_number] = u64(base) + exception_stack_size
	}
	if emergency_stack_tops[cpu_number] == 0 {
		base := memory.kernel_stack_alloc(exception_stack_size)
		if base == unsafe { nil } { panic('Cannot allocate guarded emergency stack') }
		emergency_stack_tops[cpu_number] = u64(base) + exception_stack_size
	}
	cpu.set_exception_emergency_stack(cpu_number, emergency_stack_tops[cpu_number])
	cpu.set_sp_el1(guarded_exception_tops[cpu_number])
	cpu.isb()
}

// Vector entry has saved the original registers on an independent owned
// stack. Only exact compile-time selftest labels may return; real exhaustion
// is fatal. No Thread pointer or allocation is needed to reach this report.
@[export: 'exception__stack_exhausted']
pub fn stack_exhausted(gpr_state &cpulocal.GPRState) {
	far := cpu.read_far_el1()
	resume := memory.stack_guard_probe_fixup(gpr_state.pc, far)
	if resume != 0 {
		mut state := unsafe { &cpulocal.GPRState(gpr_state) }
		state.pc = resume
		return
	}
	C.vinix_stack_guard_diagnostic(gpr_state.sp, gpr_state.pc, far)
	C.vinix_stack_guard_message(c'STACK-GUARD FATAL emergency-stack exhaustion\n')
	C.printf_panic(c'kernel stack guard: exhausted sp=0x%llx pc=0x%llx far=0x%llx\n', gpr_state.sp, gpr_state.pc, far)
	fault_handler(0x25, cpu.read_esr_el1(), far, gpr_state)
}

// Did the instruction that faulted belong to userspace?
//
// SPSR's mode field is the exact answer: M[3:0] is zero only for EL0t. The PC
// is not -- a kernel that branches through a corrupted pointer faults at a low
// address, and reading that as "userspace faulted" sends a kernel bug into the
// signal path, where it raises SIGSEGV on a current thread that an idle CPU
// does not have.
fn from_userspace(gpr_state &cpulocal.GPRState) bool {
	return gpr_state.pstate & 0xf == 0
}

// Report the next few SErrors the kernel takes rather than stop at the first, while
// a driver is being brought up on an Apple machine: there the access at fault is
// long past and, up to the M3, known by its address, and the code that was
// interrupted is whole. An SError can only be taken with interrupts on, so this CPU
// holds no lock.
pub fn tolerate_serrors(count int) {
	serrors_left = count
	refused_reads_left = max_refused_reads
}

fn survive_serror(ec u64, esr u64, far u64, gpr_state &cpulocal.GPRState) bool {
	if serrors_left <= 0 {
		return false
	}
	if !cpu.on_apple_hardware() {
		return false
	}
	// Read before the report, which takes a while, so that what is cleared
	// after it is what it was about.
	errors := cpu.apple_errors()
	fatal_report_lock.acquire()
	serrors_left--
	fatal_to_log = true
	emit_fatal_line(ec, esr, far, gpr_state)
	print('*** carrying on (vinix.serror=report) ***\n')
	fatal_to_log = false
	fatal_report_lock.release()
	cpu.clear_apple_errors(&errors)
	return true
}

// The read of a device register that the device or the fabric refused, which an Apple
// CPU reports as an external abort or a parity error. It is one instruction at the
// start of a function (kio.S), so it can be given the answer a bus gives for nobody
// there, all ones, for the driver to make out.
fn survive_refused_read(ec u64, esr u64, far u64, gpr_state &cpulocal.GPRState) bool {
	status := esr & 0x3f
	if (status != 0x10 && status != 0x18) || esr & 0x40 != 0 || refused_reads_left <= 0 {
		return false
	}
	pc := gpr_state.pc
	if pc != u64(voidptr(C.vinix_mmio_read8)) && pc != u64(voidptr(C.vinix_mmio_read16))
		&& pc != u64(voidptr(C.vinix_mmio_read32)) {
		return false
	}
	if !cpu.on_apple_hardware() {
		return false
	}
	errors := cpu.apple_errors()
	refused_reads_left--
	// The first few are told of. A driver that asks on gets its answers.
	if refused_reads_left >= max_refused_reads - 4 {
		fatal_report_lock.acquire()
		fatal_to_log = true
		emit_fatal_line(ec, esr, far, gpr_state)
		print('*** the read gets all ones (vinix.serror=report) ***\n')
		fatal_to_log = false
		fatal_report_lock.release()
	}
	cpu.clear_apple_errors(&errors)
	mut state := unsafe { &cpulocal.GPRState(gpr_state) }
	state.x0 = 0xffffffff
	state.pc = pc + 4
	return true
}

// Called from vectors.S for synchronous exceptions
@[export: 'exception__sync_handler']
pub fn sync_handler(esr u64, far u64, gpr_state &cpulocal.GPRState) {
	user_entry := from_userspace(gpr_state)
	if user_entry { proc.cpu_enter_kernel() }
	defer {
		if user_entry {
			// A successful first-touch fault can queue cgroup SIGKILL and
			// renew the scheduler quantum. Observe it before returning to EL0,
			// after page-in locks and references have unwound. Redirect onto
			// the thread's own stack as at interrupt return; kernel faults
			// keep their original continuation and never enter this boundary.
			cpu.interrupt_toggle(false)
			proc.cpu_leave_kernel()
			userland.interrupt_return(gpr_state)
		}
	}
	ec := (esr >> 26) & 0x3f // Exception Class
	if ec == 0x2f && !user_entry && survive_serror(ec, esr, far, gpr_state) {
		return
	}
	if !user_entry && ec == 0x25 && survive_refused_read(ec, esr, far, gpr_state) {
		return
	}
	if !user_entry && ec == 0x25 {
		resume := memory.stack_guard_probe_fixup(gpr_state.pc, far)
		if resume != 0 {
			mut state := unsafe { &cpulocal.GPRState(gpr_state) }
			state.pc = resume
			return
		}
		if memory.kernel_stack_guard(far) {
			C.printf_panic(c'kernel stack guard: address=0x%llx sp=0x%llx\n', far, gpr_state.sp)
		}
	}

	match ec {
		0x01 { // Trapped WFI/WFE from userspace
			// WFI and WFE are architectural hints at EL0. Hypervisors may trap
			// them to EL1, but userspace must be allowed to resume afterwards.
			if from_userspace(gpr_state) {
				mut state := unsafe { &cpulocal.GPRState(gpr_state) }
				state.pc += 4
				return
			}
			fault_handler(ec, esr, far, gpr_state)
		}
		0x00, 0x07, 0x19, 0x1d { // Undefined or unavailable FP/SVE/SME instruction
			if from_userspace(gpr_state) {
				if userland.dispatch_sync_signal(gpr_state, u8(userland.sigill)) {
					return
				}
				terminate_faulting_process(ec, esr, far, gpr_state, u8(userland.sigill))
			}
			fault_handler(ec, esr, far, gpr_state)
		}
		0x2c { // Trapped floating-point exception
			if from_userspace(gpr_state) {
				if userland.dispatch_sync_signal(gpr_state, u8(userland.sigfpe)) {
					return
				}
				terminate_faulting_process(ec, esr, far, gpr_state, u8(userland.sigfpe))
			}
			fault_handler(ec, esr, far, gpr_state)
		}
		0x30, 0x31, 0x32, 0x33, 0x34, 0x35, 0x3c {
			// Breakpoint, software step, watchpoint and the BRK instruction.
			// BRK is how __builtin_trap() and the CHECK macros of large C++
			// programs abort, so it arrives from ordinary applications rather
			// than only from a debugger.
			if from_userspace(gpr_state) {
				if userland.dispatch_sync_signal(gpr_state, u8(userland.sigtrap)) {
					return
				}
				terminate_faulting_process(ec, esr, far, gpr_state, u8(userland.sigtrap))
			}
			fault_handler(ec, esr, far, gpr_state)
		}
		0x22, 0x26 { // PC or SP alignment fault
			// Raised when a branch target or the stack pointer is not aligned,
			// which is what a corrupted pointer looks like the moment it is
			// jumped through rather than merely dereferenced. Unlike the aborts
			// below, neither has separate lower-EL and same-EL encodings, so
			// the saved mode is the only thing that says whose fault it was.
			//
			// Without this the class fell through to fault_handler(), and a
			// misaligned branch in any application halted the machine instead
			// of ending that one process -- the opposite of what every other
			// userspace fault here does, and it hides which program was at
			// fault. Linux reports both as SIGBUS.
			if from_userspace(gpr_state) {
				if userland.dispatch_sync_signal(gpr_state, u8(userland.sigbus)) {
					return
				}
				terminate_faulting_process(ec, esr, far, gpr_state, u8(userland.sigbus))
			}
			fault_handler(ec, esr, far, gpr_state)
		}
		0x18 { // Trapped MSR, MRS or system instruction
			// A read of an ID register from userspace is answered, as Linux 4.11
			// and later answer it; anything else is an illegal instruction.
			if from_userspace(gpr_state) {
				if emulate_id_register_read(esr, gpr_state) {
					return
				}
				if userland.dispatch_sync_signal(gpr_state, u8(userland.sigill)) {
					return
				}
				terminate_faulting_process(ec, esr, far, gpr_state, u8(userland.sigill))
			}
			fault_handler(ec, esr, far, gpr_state)
		}
		0x20, 0x24 { // Instruction or Data Abort from a lower EL: userspace
			exhausted := memory.exhaustions()
			fault := mmap.pf_handler(gpr_state) or {
				if memory.exhaustions() != exhausted && out_of_memory(gpr_state) {
					return
				}
				if userland.dispatch_sync_fault(gpr_state, far, esr, u8(userland.sigsegv), 0) {
					return
				}
				terminate_faulting_process(ec, esr, far, gpr_state, u8(userland.sigsegv))
				return
			}
			if fault != .resolved {
				signal := if fault == .beyond_eof { u8(userland.sigbus) } else { u8(userland.sigsegv) }
				// BUS_ADRERR and SEGV_ACCERR both have code 2.
				if userland.dispatch_sync_fault(gpr_state, far, esr, signal, 2) { return }
				terminate_faulting_process(ec, esr, far, gpr_state, signal)
			}
		}
		0x21, 0x25 { // Instruction or Data Abort from the same EL: the kernel
			// A kernel fault is a kernel bug and is reported as one. It used to
			// be told apart from a userspace fault by testing the faulting PC
			// against the higher half, which is not the same question: a kernel
			// that branches through a corrupted pointer faults at a low PC and
			// was then handed to the userspace signal path, which raises SIGSEGV
			// on the current thread. On an idle CPU there is no current thread,
			// so the report itself faulted and the original branch was never
			// named. The exception class already says which EL faulted.
			exhausted := memory.exhaustions()
			fault := mmap.pf_handler(gpr_state) or {
				if memory.exhaustions() != exhausted && out_of_memory(gpr_state) {
					return
				}
				fault_handler(ec, esr, far, gpr_state)
				return
			}
			if fault != .resolved { fault_handler(ec, esr, far, gpr_state) }
		}
		0x15 { // SVC from AArch64 (syscall)
			// Handled separately
		}
		else {
			fault_handler(ec, esr, far, gpr_state)
		}
	}
}

// The page a fault needed could not be had, for lack of memory rather than of
// a mapping. A process is killed for the memory (userland/oom.v) and the
// access runs again, which is what true asks for; a thread of the process
// killed ends here instead. A fault the kernel took on a process' page has to
// be seen through: when it cannot wait, having interrupts off, or the process
// is the one killed, its page comes out of the reserve.
fn out_of_memory(gpr_state &cpulocal.GPRState) bool {
	user := from_userspace(gpr_state)
	// PSTATE.I, as the interrupted code had it.
	if !user && gpr_state.pstate & (u64(1) << 7) != 0 {
		return userland.grant_reserve_page()
	}
	previous := cpu.interrupt_toggle(true)
	retry := memory.recover_from_exhaustion(true)
	cpu.interrupt_toggle(previous)
	if retry {
		return true
	}
	if !user {
		return userland.grant_reserve_page()
	}
	userland.exit_if_killed_for_memory()
	return false
}

// An MRS of a register in the ID space (op0 3, op1 0, CRn 0) from EL0: put
// what Linux would answer in its destination and step past it.
fn emulate_id_register_read(esr u64, gpr_state &cpulocal.GPRState) bool {
	iss := esr & 0x1ffffff
	is_read := iss & 1 != 0
	crm := (iss >> 1) & 0xf
	rt := (iss >> 5) & 0x1f
	crn := (iss >> 10) & 0xf
	op1 := (iss >> 14) & 0x7
	op2 := (iss >> 17) & 0x7
	op0 := (iss >> 20) & 0x3
	if !is_read || op0 != 3 || op1 != 0 || crn != 0 {
		return false
	}
	value := cpu.emulated_id_register(crm, op2)
	mut state := unsafe { &cpulocal.GPRState(gpr_state) }
	if rt != 31 {
		unsafe {
			*(&u64(u64(voidptr(state)) + rt * 8)) = value
		}
	}
	state.pc += 4
	return true
}

// A fault raised by a userspace instruction that no handler took over ends that
// one process, exactly as it would on Linux. Panicking the machine instead
// would let any crashing application take the system down with it, and a
// multi-process browser crashes a renderer as a matter of course.
@[noreturn]
fn terminate_faulting_process(ec u64, esr u64, far u64, gpr_state &cpulocal.GPRState, signal u8) {
	mut current_thread := proc.current_thread()
	mut name := c'?'
	mut pid := -1
	if unsafe { current_thread != 0 } {
		name = current_thread.process.name.str
		pid = current_thread.process.pid
	}
	// One line, not the full register dump: this is an application fault being
	// reported, not a kernel bug being debugged.
	C.printf(c'\n\e[31mfault\e[m: %s[%d] killed by signal %d (ec=0x%llx esr=0x%llx far=0x%llx pc=0x%llx)\n',
		name, pid, int(signal), ec, esr, far, gpr_state.pc)
	userland.exit_with_user_fault(signal, gpr_state.pc, gpr_state.sp, gpr_state.x29)
}

fn dump_reg(name &u8, val u64) {
	uart.puts(name)
	uart.puts(c'=0x')
	uart_put_hex(val)
}

fn fault_handler(ec u64, esr u64, far u64, gpr_state &cpulocal.GPRState) {
	// The full register dump below goes to the UART, which is dead on Apple
	// hardware. Put the essentials on the framebuffer too (the same print path
	// the boot log uses), so a kernel fault is visible on a machine with no
	// serial rather than a silent freeze.
	// A red bar at row 56, drawn without locks or allocation, marks a fault
	// even if the text path below cannot run (lock held, allocator wedged).
	term.early_stage_mark(56)
	fatal_report_lock.acquire()
	defer {
		fatal_report_lock.release()
	}
	emit_fatal_line(ec, esr, far, gpr_state)

	uart.puts(c'FATAL EXCEPTION: ec=0x')
	uart_put_hex(ec)
	uart.puts(c' esr=0x')
	uart_put_hex(esr)
	uart.puts(c' far=0x')
	uart_put_hex(far)
	uart.puts(c' pc=0x')
	uart_put_hex(gpr_state.pc)
	uart.puts(c'\n')
	// Dump ALL registers
	dump_reg(c' x0', gpr_state.x0)
	dump_reg(c'  x1', gpr_state.x1)
	dump_reg(c'  x2', gpr_state.x2)
	dump_reg(c'  x3', gpr_state.x3)
	uart.puts(c'\n')
	dump_reg(c' x4', gpr_state.x4)
	dump_reg(c'  x5', gpr_state.x5)
	dump_reg(c'  x6', gpr_state.x6)
	dump_reg(c'  x7', gpr_state.x7)
	uart.puts(c'\n')
	dump_reg(c' x8', gpr_state.x8)
	dump_reg(c'  x9', gpr_state.x9)
	dump_reg(c'  x10', gpr_state.x10)
	dump_reg(c'  x11', gpr_state.x11)
	uart.puts(c'\n')
	dump_reg(c' x12', gpr_state.x12)
	dump_reg(c'  x13', gpr_state.x13)
	dump_reg(c'  x14', gpr_state.x14)
	dump_reg(c'  x15', gpr_state.x15)
	uart.puts(c'\n')
	dump_reg(c' x16', gpr_state.x16)
	dump_reg(c'  x17', gpr_state.x17)
	dump_reg(c'  x18', gpr_state.x18)
	dump_reg(c'  x19', gpr_state.x19)
	uart.puts(c'\n')
	dump_reg(c' x20', gpr_state.x20)
	dump_reg(c'  x21', gpr_state.x21)
	dump_reg(c'  x22', gpr_state.x22)
	dump_reg(c'  x23', gpr_state.x23)
	uart.puts(c'\n')
	dump_reg(c' x24', gpr_state.x24)
	dump_reg(c'  x25', gpr_state.x25)
	dump_reg(c'  x26', gpr_state.x26)
	dump_reg(c'  x27', gpr_state.x27)
	uart.puts(c'\n')
	dump_reg(c' x28', gpr_state.x28)
	dump_reg(c'  x29', gpr_state.x29)
	dump_reg(c'  x30', gpr_state.x30)
	dump_reg(c'  sp', gpr_state.sp)
	uart.puts(c'\n')

	// Show process info
	{
		mut current_thread := proc.current_thread()
		if unsafe { current_thread != 0 } {
			uart.puts(c'PROCESS: pid=')
			uart.put_dec(u64(current_thread.process.pid))
			uart.puts(c' name=')
			uart.puts(current_thread.process.name.str)
			uart.puts(c'\n')
		}
	}

	// For UDF/uncategorized (ec=0x0) or any userspace crash, dump PTE and memory
	// at PC. Only where there is a userspace address space to read it out of:
	// this walks the faulting thread's pagemap.
	if ec == 0x0 && from_userspace(gpr_state) && proc.current_thread() != unsafe { nil } {
		mut current_thread := proc.current_thread()
		pc_page := gpr_state.pc & ~(page_size - 1)
		phys := current_thread.process.pagemap.virt2phys(pc_page) or { u64(0) }
		pte_p := current_thread.process.pagemap.virt2pte(pc_page, false) or { unsafe { &u64(0) } }
		mut pte_val := u64(0)
		if pte_p != unsafe { &u64(0) } {
			pte_val = unsafe { *pte_p }
		}
		uart.puts(c'PC PAGE: virt=0x')
		uart_put_hex(pc_page)
		uart.puts(c' phys=0x')
		uart_put_hex(phys)
		uart.puts(c' pte=0x')
		uart_put_hex(pte_val)
		uart.puts(c'\n')

		// Dump 32 bytes of instructions at PC (read via HHDM)
		if phys != 0 {
			pc_offset := gpr_state.pc & (page_size - 1)
			kernel_addr := phys + higher_half + pc_offset
			uart.puts(c'INSN AT PC (via HHDM):\n')
			for ioff := u64(0); ioff < 32; ioff += 4 {
				uart.puts(c'  0x')
				uart_put_hex(gpr_state.pc + ioff)
				uart.puts(c': 0x')
				word := unsafe { *&u32(kernel_addr + ioff) }
				uart_put_hex(u64(word))
				uart.puts(c'\n')
			}
		}

		// Dump mmap ranges covering PC
		uart.puts(c'MMAP RANGES covering PC:\n')
		for ri := u64(0); ri < current_thread.process.pagemap.mmap_ranges.len; ri++ {
			r := unsafe { &mmap.MmapRangeLocal(current_thread.process.pagemap.mmap_ranges[ri]) }
			if gpr_state.pc >= r.base && gpr_state.pc < r.base + r.length {
				uart.puts(c'  base=0x')
				uart_put_hex(r.base)
				uart.puts(c' len=0x')
				uart_put_hex(r.length)
				uart.puts(c' prot=')
				uart.put_dec(u64(u32(r.prot)))
				uart.puts(c' flags=0x')
				uart_put_hex(u64(u32(r.flags)))
				uart.puts(c'\n')
			}
		}

		// Dump user stack: 64 bytes below SP and 128 bytes above SP
		// The recently-popped frame (from ldp x29,x30,[sp],#N) is below sp
		sp_val := gpr_state.sp
		dump_start := if sp_val >= 64 { sp_val - 64 } else { u64(0) }
		uart.puts(c'USER STACK around SP=0x')
		uart_put_hex(sp_val)
		uart.puts(c':\n')
		for si := dump_start; si < sp_val + 128; si += 8 {
			si_page := si & ~(page_size - 1)
			si_phys := current_thread.process.pagemap.virt2phys(si_page) or { continue }
			si_offset := si & (page_size - 1)
			if si_offset + 8 > page_size {
				continue
			}
			si_kernel := si_phys + higher_half + si_offset
			val := unsafe { *&u64(si_kernel) }
			if si == sp_val {
				uart.puts(c'  [SP   ] 0x')
			} else if si < sp_val {
				uart.puts(c'  [sp-0x')
				uart_put_hex(sp_val - si)
				uart.puts(c'] 0x')
			} else {
				uart.puts(c'  [sp+0x')
				uart_put_hex(si - sp_val)
				uart.puts(c'] 0x')
			}
			uart_put_hex(si)
			uart.puts(c' = 0x')
			uart_put_hex(val)
			if val == u64(0x220000) {
				uart.puts(c' *** 0x220000 ***')
			}
			uart.puts(c'\n')
		}
	}

	// Dump PTE info for instruction abort or user data abort
	if ec == 0x20 || ec == 0x24 {
		mut current_thread := proc.current_thread()
		page_addr := far & ~(memory.page_size - 1)
		phys := current_thread.process.pagemap.virt2phys(page_addr) or { u64(0) }
		pte_p := current_thread.process.pagemap.virt2pte(page_addr, false) or { unsafe { &u64(0) } }
		mut pte_val := u64(0)
		if pte_p != unsafe { &u64(0) } {
			pte_val = unsafe { *pte_p }
		}
		uart.puts(c'PTE DUMP: page=0x')
		uart_put_hex(page_addr)
		uart.puts(c' phys=0x')
		uart_put_hex(phys)
		uart.puts(c' pte=0x')
		uart_put_hex(pte_val)
		uart.puts(c'\n')
		// Also dump the ELF loader mmap ranges covering this address
		uart.puts(c'MMAP RANGES covering FAR:\n')
		for ri := u64(0); ri < current_thread.process.pagemap.mmap_ranges.len; ri++ {
			r := unsafe { &mmap.MmapRangeLocal(current_thread.process.pagemap.mmap_ranges[ri]) }
			if far >= r.base && far < r.base + r.length {
				uart.puts(c'  base=0x')
				uart_put_hex(r.base)
				uart.puts(c' len=0x')
				uart_put_hex(r.length)
				uart.puts(c' prot=')
				uart.put_dec(u64(u32(r.prot)))
				uart.puts(c' flags=0x')
				uart_put_hex(u64(u32(r.flags)))
				uart.puts(c'\n')
			}
		}
	}

	// For musl a_crash (data abort at NULL from aligned_alloc)
	if ec == 0x24 && gpr_state.pc == 0x40028d80 {
		chunk := gpr_state.x1
		if chunk != 0 {
			// Dump 256 bytes around chunk
			uart.puts(c'\n=== CHUNK MEMORY at 0x')
			uart_put_hex(chunk)
			uart.puts(c' ===\n')
			dump_base := (chunk - 64) & ~u64(7)
			for off := u64(0); off < 256; off += 8 {
				addr := dump_base + off
				uart.puts(c'  ')
				uart_put_hex(addr)
				uart.puts(c': ')
				uart_put_hex(unsafe { *&u64(addr) })
				uart.puts(c'\n')
			}

			// Check for physical page aliasing: walk TTBR0 page table to find
			// ALL virtual addresses mapped to the same physical page as chunk
			mut current_thread := proc.current_thread()
			chunk_phys := current_thread.process.pagemap.virt2phys(chunk & ~(memory.page_size - 1)) or {
				uart.puts(c'  Chunk page not mapped!\n')
				u64(0)
			}
			if chunk_phys != 0 {
				uart.puts(c'\n=== PHYS PAGE ALIASING CHECK for phys=0x')
				uart_put_hex(chunk_phys)
				uart.puts(c' ===\n')
				hh := higher_half
				pt_top := current_thread.process.pagemap.top_level
				mut alias_count := 0
				for l1i := u64(0); l1i < memory.page_size / 8; l1i++ {
					l1e := unsafe { *&u64(u64(pt_top) + hh + l1i * 8) }
					if l1e & 1 == 0 {
						continue
					}
					l2_base := l1e & memory.pte_flags_mask
					for l2i := u64(0); l2i < memory.page_size / 8; l2i++ {
						l2e := unsafe { *&u64(l2_base + hh + l2i * 8) }
						if l2e & 1 == 0 {
							continue
						}
						l3_base := l2e & memory.pte_flags_mask
						for l3i := u64(0); l3i < memory.page_size / 8; l3i++ {
								l3e := unsafe { *&u64(l3_base + hh + l3i * 8) }
								if l3e & 1 == 0 {
									continue
								}
								phys := l3e & memory.pte_flags_mask
								if phys == chunk_phys {
									virt := (l1i << 36) | (l2i << 25) | (l3i << 14)
									uart.puts(c'  VIRT=0x')
									uart_put_hex(virt)
									uart.puts(c' PTE=0x')
									uart_put_hex(l3e)
									if virt == (chunk & ~(memory.page_size - 1)) {
										uart.puts(c' (expected)')
									} else {
										uart.puts(c' *** ALIAS! ***')
									}
									uart.puts(c'\n')
									alias_count++
								}
							}
						}
					}
				if alias_count <= 1 {
					uart.puts(c'  No aliasing found (page mapped once)\n')
				} else {
					uart.puts(c'  WARNING: page mapped ')
					uart.put_dec(u64(alias_count))
					uart.puts(c' times!\n')
				}
			}

			// Dump mmap ranges containing this address
			uart.puts(c'\n=== MMAP RANGES for chunk ===\n')
			for ri := u64(0); ri < current_thread.process.pagemap.mmap_ranges.len; ri++ {
				r := unsafe { &mmap.MmapRangeLocal(current_thread.process.pagemap.mmap_ranges[ri]) }
				if chunk >= r.base && chunk < r.base + r.length {
					uart.puts(c'  base=0x')
					uart_put_hex(r.base)
					uart.puts(c' len=0x')
					uart_put_hex(r.length)
					uart.puts(c' prot=')
					uart.put_dec(u64(r.prot))
					uart.puts(c' flags=0x')
					uart_put_hex(u64(r.flags))
					uart.puts(c'\n')
				}
			}
		}
	}
	// Dump syscall ring buffer on any crash
	C.sc_dump_ring()
	// For user-space faults, kill the process instead of hanging. Decided from
	// the saved mode and not from the faulting PC: a kernel branch through a
	// corrupted pointer lands at a low PC too, and exiting a process on its
	// behalf needs a current thread that the CPU which took it may not have.
	if from_userspace(gpr_state) && proc.current_thread() != unsafe { nil }
		&& segfault_kill_fn != unsafe { nil } {
		mut signum := 139 // 128 + 11 (SIGSEGV) — default
		if ec == 0x0 {
			signum = 134 // 128 + 6 (SIGABRT)
		}
		uart.puts(c'Killing user process (sig=')
		uart.put_dec(u64(signum))
		uart.puts(c')\n')
		segfault_kill_fn(voidptr(gpr_state), signum)
		return
	}
	for {}
}

fn uart_put_hex(val u64) {
	hex := c'0123456789abcdef'
	mut buf := [17]u8{}
	mut i := 16
	buf[i] = 0
	mut v := val
	if v == 0 {
		uart.putc(u8(`0`))
		return
	}
	for v > 0 && i > 0 {
		i--
		buf[i] = u8(unsafe { hex[v & 0xf] })
		v >>= 4
	}
	for i < 16 {
		uart.putc(buf[i])
		i++
	}
}

// Called from vectors.S for IRQ exceptions
@[export: 'exception__irq_handler']
pub fn irq_handler(gpr_state &cpulocal.GPRState) {
	if from_userspace(gpr_state) { proc.cpu_enter_kernel() }
	irq_dispatch(gpr_state)
}

__global (
	irq_dispatch_fn fn (voidptr)
	segfault_kill_fn fn (voidptr, int)
)

fn default_irq_dispatch(_ voidptr) {
	C.printf(c'IRQ received but no dispatch handler registered\n')
}

pub fn irq_dispatch(gpr_state &cpulocal.GPRState) {
	irq_dispatch_fn(voidptr(gpr_state))
}

pub fn register_irq_dispatch(handler fn (voidptr)) {
	irq_dispatch_fn = handler
}

pub fn register_segfault_handler(handler fn (voidptr, int)) {
	segfault_kill_fn = handler
}
