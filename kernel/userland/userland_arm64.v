module userland

import fs
import futex
import memory
import memory.mmap
import elf
import sched
import file
import proc
import aarch64.cpu.local as cpulocal
import aarch64.cpu
import katomic
import krandom
import posixtimer
import errno
import lib
import strings
import resource
import usercopy
import stat

const gpu_desktop_executable = '/usr/bin/vinix-desktop-gpu'

// V's print path reaches both the UART and framebuffer console in production
// kernels. C.printf is intentionally compiled to a no-op in PROD, so it must
// not be used for boot diagnostics that need to be visible on the M1 panel.
fn gpu_exec_trace(enabled bool, stage string) {
	if enabled {
		C.kprintf(c'exec[gpu]: %.*s\n', i32(stage.len), stage.str)
	}
}

union SigVal {
	sival_int i32
	sival_ptr voidptr
}

pub struct SigInfo {
pub mut:
	si_signo  i32
	si_code   i32
	si_errno  i32
	si_pid    i32
	si_uid    i32
	si_addr   voidptr
	si_status i32
	si_value  SigVal
}

pub fn syscall_sigentry(_ voidptr, sigentry u64) (u64, u64) {
	mut t := proc.current_thread()

	t.sigentry = sigentry

	return 0, 0
}

// A Linux signal frame begins with a header of Vinix's own that only
// rt_sigreturn reads: the mask to restore, the address of the public
// ucontext, the registers, and the cookie that signs the frame (see
// proc/sigcookie.v). siginfo_t and the ucontext follow.
fn linux_frame_cookie_offset() u64 {
	return 16 + sizeof(cpulocal.GPRState)
}

fn linux_frame_info_offset() u64 {
	return lib.align_up(linux_frame_cookie_offset() + sizeof(u64), 16)
}

fn linux_frame_ucontext_offset() u64 {
	return linux_frame_info_offset() + 128
}

// Whether the frame at `frame` was one the kernel built for this process, and
// if so spend its cookie, so that the frame cannot be returned through twice.
fn take_sigframe_cookie(frame u64, cookie_address u64) bool {
	mut cookie := u64(0)
	if !usercopy.copy_from_user(voidptr(&cookie), cookie_address, sizeof(u64)) {
		return false
	}
	if cookie != proc.sigframe_cookie(proc.current_thread().process, frame) {
		return false
	}
	spent := u64(0)
	return usercopy.copy_to_user(cookie_address, voidptr(&spent), sizeof(u64))
}

// rt_sigreturn(2). The handler's stack frame holds the context to go back to,
// so this writes it straight into the exception frame the syscall path is about
// to restore. x0 is returned as the syscall result because handle_svc stores it
// over the frame's x0 slot on the way out.
fn valid_sigreturn_context(context &cpulocal.GPRState) bool {
	user_limit := memory.user_address_limit()
	// Only the signal frame must be 16-byte aligned. An asynchronous signal
	// can interrupt user code with a transiently unaligned SP; Linux resumes
	// that context without requiring the interrupted SP to be aligned.
	return context.pc != 0 && context.pc < user_limit && context.sp != 0
		&& context.sp < user_limit
}

fn sanitize_sigreturn_context(mut context cpulocal.GPRState) {
	// The shared architecture mask excludes M[4:0], DAIF, single-step and every
	// reserved bit. M[4:0] therefore remains EL0t after sanitization.
	context.pstate &= cpu.pstate_user_mask
}

pub fn syscall_sigreturn(gpr_state_ptr voidptr, context_arg voidptr, old_mask_arg u64) (u64, u64) {
	mut t := unsafe { proc.current_thread() }

	cpu.interrupt_toggle(false)

	mut frame := unsafe { &cpulocal.GPRState(gpr_state_ptr) }
	mut restored := cpulocal.GPRState{}
	mut restored_mask := u64(0)
	mut restored_stack := [3]u64{}
	mut restore_stack := false

	if t.sigentry != 0 {
		// Vinix/mlibc mode: context and mask passed as args (user x0, x1)
		if u64(context_arg) & 0xf != 0 {
			return errno.err, errno.einval
		}
		// The cookie follows the registers; a context the kernel did not
		// build is an attack, not a mistake.
		if !take_sigframe_cookie(u64(context_arg), u64(context_arg) + sizeof(cpulocal.GPRState)) {
			exit_with_fatal_signal(u8(sigsegv))
		}
		if !usercopy.copy_from_user(voidptr(&restored), u64(context_arg), sizeof(cpulocal.GPRState)) {
			return errno.err, errno.efault
		}
		restored_mask = old_mask_arg
	} else {
		// Linux/musl mode: read from the signal frame at the user SP. musl's
		// __restore_rt enters here with SP pointing at the frame dispatch left.
		// Frame layout: [prev_mask(8)] [ucontext address(8)]
		//               [GPRState(sizeof)] [optional siginfo and ucontext]
		user_sp := frame.sp
		if user_sp & 0xf != 0 {
			return errno.err, errno.einval
		}
		// Nothing in the frame is believed until its cookie is: a forged
		// frame is an attack, not a mistake.
		if !take_sigframe_cookie(user_sp, user_sp + linux_frame_cookie_offset()) {
			exit_with_fatal_signal(u8(sigsegv))
		}

		mut prev_mask := u64(0)
		mut public_context := u64(0)
		if !usercopy.copy_from_user(voidptr(&prev_mask), user_sp, sizeof(u64)) {
			return errno.err, errno.efault
		}
		if !usercopy.copy_from_user(voidptr(&public_context), user_sp + 8, sizeof(u64)) {
			return errno.err, errno.efault
		}
		if !usercopy.copy_from_user(voidptr(&restored), user_sp + 16, sizeof(cpulocal.GPRState)) {
			return errno.err, errno.efault
		}
		// SA_SIGINFO handlers receive a real AArch64 ucontext and are allowed to
		// edit it. HotSpot's guard-page handler, for example, redirects the saved
		// PC to its stack-overflow continuation. Restore those edits instead of
		// blindly resuming the private snapshot and faulting forever.
		if public_context != 0 {
			// The kernel put the ucontext right after the header; a pointer
			// anywhere else would bring back registers the cookie never
			// covered.
			if public_context != user_sp + linux_frame_ucontext_offset() {
				exit_with_fatal_signal(u8(sigsegv))
			}
			if !usercopy.copy_from_user(unsafe { voidptr(&restored_stack[0]) }, public_context + 16, stack_t_size) {
				return errno.err, errno.efault
			}
			restore_stack = true
			if !usercopy.copy_from_user(voidptr(&restored.x0), public_context + 184, 31 * sizeof(u64)) {
				return errno.err, errno.efault
			}
			if !usercopy.copy_from_user(voidptr(&restored.sp), public_context + 432, 3 * sizeof(u64)) {
				return errno.err, errno.efault
			}
			if !usercopy.copy_from_user(voidptr(&prev_mask), public_context + 40, sizeof(u64)) {
				return errno.err, errno.efault
			}
			if !restore_fpsimd(public_context + 464) {
				return errno.err, errno.efault
			}
		}
		restored_mask = prev_mask
	}

	if !valid_sigreturn_context(&restored) {
		return errno.err, errno.einval
	}
	sanitize_sigreturn_context(mut restored)
	if restore_stack {
		// Linux AArch64 has already restored the interrupted SP when applying
		// uc_stack. In particular, a return to the main stack can replace it.
		restore_sigaltstack(unsafe { voidptr(&restored) }, restored_stack[0], u32(restored_stack[1]),
			restored_stack[2])
	}

	t.gpr_state = restored
	t.masked_signals = restored_mask & ~unblockable_mask()

	t.on_sigaltstack = false

	unsafe {
		*frame = t.gpr_state
	}

	return t.gpr_state.x0, 0
}

fn C.vinix_aarch64_fpu_save(state voidptr)

fn C.vinix_aarch64_fpu_restore(state voidptr)

// Linux's struct fpsimd_context: a record header, FPSR, FPCR and the 32
// vector registers. The kernel's own save area is the registers, then FPSR
// and FPCR, 520 bytes.
const fpsimd_magic = u32(0x46508001)
const fpsimd_context_size = u32(528)
const fpsimd_state_size = 520

// Find the fpsimd_context among the extension records of a signal frame's
// ucontext, at `records`, and load the FP/SIMD registers from it. A frame
// without one leaves them as they are. False when the frame is not there to
// read.
fn restore_fpsimd(records u64) bool {
	mut offset := u64(0)
	for offset + 8 <= 4096 {
		mut header := [2]u32{}
		if !usercopy.copy_from_user(voidptr(&header[0]), records + offset, 8) {
			return false
		}
		magic := header[0]
		size := u64(header[1])
		if magic == 0 || size < 8 || offset + size > 4096 {
			return true
		}
		if magic == fpsimd_magic && size == u64(fpsimd_context_size) {
			mut record := [528]u8{}
			if !usercopy.copy_from_user(voidptr(&record[0]), records + offset, 528) {
				return false
			}
			mut state := [fpsimd_state_size]u8{}
			unsafe {
				C.memcpy(&state[0], &record[16], 512)
				*&u32(&state[512]) = *&u32(&record[8])
				*&u32(&state[516]) = *&u32(&record[12])
			}
			C.vinix_aarch64_fpu_restore(voidptr(&state[0]))
			return true
		}
		offset += size
	}
	return true
}

// Dispatch a signal to _self_, called from the scheduler at the
// end of syscalls, or from exception handlers.
// Linux gives an AArch64 signal handler whose sigaction sets no SA_RESTORER a
// return into the vDSO's __kernel_rt_sigreturn. glibc relies on that and
// leaves sa_restorer unset -- it is whatever its stack held -- so every
// handler of a glibc program returned into garbage: bash and dash died of
// the SIGCHLD of their first child. There is no vDSO here; every program gets
// a page holding just that: mov x8, #139 (rt_sigreturn); svc #0. It sits
// somewhere in the gigabyte above the highest place the stack can start, a
// different page for every program, as OpenBSD places its signal trampoline:
// a gadget at a fixed address is one an exploit needs no leak to find.
const sigreturn_page_base = u64(0x70000000000)
const sigreturn_page_span = u64(0x40000000)
const linux_sa_restorer = 0x04000000

fn sigreturn_page_address(randomize bool) u64 {
	if !randomize { return sigreturn_page_base }
	mut random := u64(0)
	krandom.fill(voidptr(&random), sizeof(random), true)
	return sigreturn_page_base + (random % (sigreturn_page_span / page_size)) * page_size
}

fn install_sigreturn_page(mut pagemap memory.Pagemap, randomize bool) ?u64 {
	page := memory.pmm_alloc(1)
	if page == unsafe { nil } {
		errno.set(errno.enomem)
		return none
	}
	code := unsafe { &u32(u64(page) + higher_half) }
	unsafe {
		code[0] = u32(0xd2801168)
		code[1] = u32(0xd4000001)
	}
	cpu.sync_instruction_cache(u64(page) + higher_half, page_size)
	address := sigreturn_page_address(randomize)
	mmap.map_range(mut pagemap, address, u64(page), page_size, mmap.prot_read | mmap.prot_exec,
		mmap.map_private) or {
		memory.pmm_free(page, 1)
		return none
	}
	return address
}

// Where a Linux handler returns: its own restorer if it asked for one with
// SA_RESTORER, as musl does, or the process's rt_sigreturn page.
fn signal_restorer(process &proc.Process, sigaction &proc.SigAction) u64 {
	if sigaction.sa_flags & linux_sa_restorer != 0 && sigaction.sa_restorer != unsafe { nil } {
		return u64(sigaction.sa_restorer)
	}
	return process.sigreturn_page
}

// Whether a signal the current thread does not block waits for it, one that
// may be delivered at any instruction. Only a Linux frame keeps the FP/SIMD
// registers; a native program's is delivered at its next syscall, as before.
pub fn async_signal_deliverable() bool {
	t := proc.current_thread()
	if unsafe { t == nil } || t.sigentry != 0 {
		return false
	}
	return proc.pending_signals(t) & ~t.masked_signals != 0
}

// The scheduler can restore a selected thread without running the lower-EL
// interrupt exit. Redirect that return first, just as AMD64 interrupt_return
// does, so handler signals and must_exit cannot wait forever in two busy
// sibling loops. This only writes trusted kernel-owned context.
pub fn interrupt_return(context &cpulocal.GPRState) {
	mut t := proc.current_thread()
	if t == unsafe { nil } || context.pstate & 0xf != 0 { return }
	pending := proc.pending_signals(t)
	deliverable := ~t.masked_signals | unblockable_mask()
	if !katomic.load(&t.must_exit) && !owes_job_stop(t) && pending & deliverable == 0 { return }
	t.async_context = *context
	mut frame := unsafe { context }
	frame.pc = u64(voidptr(async_signal_entry))
	frame.sp = t.kernel_stack & ~u64(0xf)
	frame.x30 = 0
	frame.pstate = (cpu.read_currentel() << 2) | 1 | u64(0x3c0) | kernel_pstate_pan
	proc.cpu_enter_kernel()
}

fn C.sched_switch_context(voidptr, u64)

@[noreturn]
fn async_signal_entry() {
	cpu.interrupt_toggle(false)
	mut t := proc.current_thread()
	mut context := t.async_context
	exit_if_told_to()
	job_boundary()
	// The scheduler restored this thread's SIMD state before redirecting its
	// frame. Dispatch uses the existing fpsimd signal-frame save/restore path;
	// a no-op dispatch also leaves the live SIMD registers intact.
	if t.sigentry != 0 {
		// Native signal frames do not retain SIMD. Keep their custom handlers
		// at syscall boundaries, but deliver fatal signals on our owned stack.
		dispatch_fatal_signal(&context)
	} else {
		dispatch_a_signal(&context)
	}
	t.gpr_state = context
	proc.cpu_leave_kernel()
	C.sched_switch_context(voidptr(&t.gpr_state), t.kernel_stack)
	for {}
}

pub fn dispatch_a_signal(context &cpulocal.GPRState) {
	dispatch_a_signal_with_fault(context, 0, 0, 0, 0)
}

// Native signal frames lack SIMD state, so the asynchronous trampoline only
// dispatches fatal dispositions for that ABI. Custom native handlers stay at
// syscall boundaries. Linux handlers use the complete fpsimd frame above.
pub fn dispatch_fatal_signal(_ &cpulocal.GPRState) {
	job_boundary()
	mut t := proc.current_thread()
	if unsafe { t == nil } {
		return
	}
	pending := proc.pending_signals(t)
	if pending & (u64(1) << (sigkill - 1)) != 0 {
		exit_with_fatal_signal(u8(sigkill))
	}
	for i := u8(0); i < 64; i++ {
		bit := u64(1) << i
		if pending & bit == 0 || (int(i) + 1 != sigstop && t.masked_signals & bit != 0) {
			continue
		}
		signum := int(i) + 1
		if signum == sigstop || (stop_signal(signum) && t.sigactions[signum].sa_sigaction == sig_dfl) {
			mut process := t.process
			process.job_lock.acquire()
			selected := katomic.btr(mut &t.pending_signals, i)
			if selected { t.job_delivered_stop_generation = t.job_stop_generation }
			process.job_lock.release()
			if selected { request_group_stop(mut t, signum) }
			return
		}
		if t.sigactions[signum].sa_sigaction != sig_dfl || has_default_ignore_action(signum)
			|| signum == sigcont || signum == sigstop || signum == sigtstp
			|| signum == sigttin || signum == sigttou {
			continue
		}
		if katomic.btr(mut &t.pending_signals, i)
			|| katomic.btr(mut &t.process.shared_pending_signals, i) {
			exit_with_fatal_signal(u8(signum))
		}
	}
}

const linux_sa_restart = 0x10000000

// A syscall that a signal interrupted before it had done anything returns
// ERESTARTSYS. Rewind to the SVC so that it runs again once the signal has
// been dealt with, as Linux does: Go programs rely on SA_RESTART for calls
// they do not retry themselves, such as runc's blocking open of its exec FIFO,
// while the runtime preempts goroutines with SIGURG. The signal dispatched
// next takes the rewind back if its handler was installed without SA_RESTART.
pub fn prepare_syscall_restart(context &cpulocal.GPRState) {
	mut ctx := unsafe { context }
	mut t := proc.current_thread()
	nr := i32(ctx.x8)
	job_ipc := ctx.x0 == u64(-i64(errno.eintr)) && (nr == 188 || nr == 189)
		&& job_wake_restarts_syscall(t)
	if ctx.x0 != u64(-i64(proc.interrupted_errno)) && !job_ipc { return }
	ctx.x0 = t.syscall_x0
	ctx.pc -= 4
	t.restarting_syscall = true
}

// Linux SA_SIGINFO handlers need the fault address and a usable ucontext. QEMU
// user mode depends on both: translated memory accesses deliberately fault in
// the host and its SIGSEGV handler turns that host context into a guest fault.
fn dispatch_a_signal_with_fault(context &cpulocal.GPRState, fault_signal u8,
	fault_address u64, fault_esr u64, fault_code i32) {
	synchronous := fault_signal != 0
	job_boundary()
	mut t := unsafe { proc.current_thread() }
	restarting := t.restarting_syscall
	t.restarting_syscall = false
	which, shared := take_pending_signal(mut t)
	seccomp_info := take_seccomp_signal(mut t, which, shared)

	if which == -1 {
		return
	}
	// Timer or sender information, taken with the claim it describes.
	timer_info := posixtimer.take_signal_info(mut t, which, shared)

	sigaction := take_signal_action(mut t, which, t.sigentry == 0)
	handler := sigaction.sa_sigaction

	if which == sigstop || (handler == sig_dfl && stop_signal(which)) {
		request_group_stop(mut t, which)
		return
	}
	if handler == sig_ign { return }
	if handler == sig_dfl {
		if !has_default_ignore_action(which) && which != sigcont {
			if which == int(fault_signal) {
				exit_with_user_fault(u8(which), context.pc, context.sp, context.x29)
			}
			exit_with_fatal_signal(u8(which))
		}
		return
	}

	// A handler that did not ask for SA_RESTART sees the syscall fail with
	// EINTR instead of running again behind its back.
	if restarting && sigaction.sa_flags & sa_restart == 0 && sigaction.sa_flags & linux_sa_restart == 0 {
		mut ctx := unsafe { context }
		ctx.pc += 4
		ctx.x0 = u64(-i64(4))
	}

	// A sigsuspend(2) that installed a temporary mask wants the frame to carry
	// the mask from before the call, so that sigreturn restores that one.
	mut previous_mask := t.masked_signals
	if t.saved_mask_valid {
		previous_mask = t.saved_mask
		t.saved_mask_valid = false
	}

	t.masked_signals |= sigaction.sa_mask
	// Check SA_NODEFER: Vinix value (0x40) OR Linux value (0x40000000)
	if sigaction.sa_flags & sa_nodefer == 0 && sigaction.sa_flags & int(0x40000000) == 0 {
		t.masked_signals |= u64(1) << (which - 1)
	}

	// SA_ONSTACK runs the handler on the stack sigaltstack(2) registered, which
	// is the only way a SIGSEGV handler can run after a stack overflow.
	mut stack_top := context.sp
	if wants_altstack(t, sigaction, context) {
		stack_top = lib.align_down(t.sigaltstack_sp + t.sigaltstack_size, 16)
		t.on_sigaltstack = true
	}

	if t.sigentry != 0 {
		// ── Vinix/mlibc mode: dispatch via sigentry trampoline ──
		// ARM64 has no redzone. Use the live user SP from the kernel stack
		// frame (or the alternate stack), NOT t.gpr_state.sp which is stale
		// from the last timer preemption.
		mut signal_sp := lib.align_down(stack_top, 16)

		// The registers, then the cookie that signs them.
		signal_sp -= sizeof(cpulocal.GPRState) + sizeof(u64)
		signal_sp = lib.align_down(signal_sp, 16)
		return_context_addr := signal_sp
		cookie := proc.sigframe_cookie(t.process, return_context_addr)

		mut siginfo_sp := signal_sp - sizeof(SigInfo)
		siginfo_sp = lib.align_down(siginfo_sp, 16)

		mut siginfo := SigInfo{}
		siginfo.si_signo = i32(which)
		if timer_info.sent {
			siginfo.si_code = i32(timer_info.code)
			siginfo.si_pid = timer_info.pid
			siginfo.si_uid = i32(timer_info.uid)
		}

		// The stack may be unmapped or too small for the frame, for instance a
		// preemption signal that arrives with the SP deep in a small stack.
		// Write it through the pagemap so that turns into a killed process, as
		// on Linux, rather than a kernel-mode fault that takes the machine down.
		if !usercopy.copy_to_user(return_context_addr, voidptr(context), sizeof(cpulocal.GPRState))
			|| !usercopy.copy_to_user(return_context_addr + sizeof(cpulocal.GPRState), voidptr(&cookie),
			sizeof(u64))
			|| !usercopy.copy_to_user(siginfo_sp, voidptr(&siginfo), sizeof(SigInfo)) {
			exit_with_fatal_signal(u8(sigsegv))
		}

		t.gpr_state = *context
		t.gpr_state.sp = siginfo_sp
		t.gpr_state.pc = t.sigentry
		t.gpr_state.x0 = u64(which)
		t.gpr_state.x1 = siginfo_sp
		t.gpr_state.x2 = u64(handler)
		t.gpr_state.x3 = return_context_addr
		t.gpr_state.x4 = previous_mask

		enter_handler(mut t, context)
	} else if signal_restorer(t.process, &sigaction) != 0 {
		// ── Linux mode: set up signal frame on user stack ──
		// Frame layout: [prev_mask(8)] [pad(8)] [GPRState(sizeof)]
		// A three-argument SA_SIGINFO handler appends siginfo_t and an AArch64
		// ucontext_t. Synchronous faults always require those objects as well.
		// rt_sigreturn still consumes the compact private header at the front;
		// the appended ABI objects are for three-argument handlers.
		//
		// Every frame carries the ucontext, and in it the FP/SIMD registers,
		// as Linux's do: a signal may now arrive at any instruction a thread
		// runs in userspace, not only at a syscall, where the code it cuts
		// into has live values in all of them. rt_sigreturn puts them back.
		wants_siginfo := synchronous || sigaction.sa_flags & sa_siginfo != 0
			|| sigaction.sa_flags & 4 != 0 // Linux SA_SIGINFO
		context_offset := u64(16)
		info_offset := linux_frame_info_offset()
		ucontext_offset := linux_frame_ucontext_offset()
		ucontext_size := u64(4560)
		frame_size := ucontext_offset + ucontext_size
		mut signal_sp := lib.align_down(stack_top - frame_size, 16)
		uc_address := signal_sp + ucontext_offset

		// Build the whole frame in kernel memory, then push it to the user
		// stack with a single checked copy. A preemption signal can arrive
		// with the SP deep in a small goroutine stack, so the frame may not
		// fit; the checked copy turns that into a killed process (Linux
		// force_sigsegv) instead of a kernel-mode fault that kills the machine.
		mut frame := []u8{len: int(frame_size)} @[freed]
		base := u64(frame.data)
		unsafe {
			*&u64(base) = previous_mask
			// The private header points rt_sigreturn at the public context so
			// changes made by a three-argument handler are not discarded.
			*&u64(base + 8) = uc_address
			C.memcpy(voidptr(base + context_offset), context, sizeof(cpulocal.GPRState))
			*&u64(base + linux_frame_cookie_offset()) = proc.sigframe_cookie(t.process, signal_sp)
		}

		info_base := base + info_offset
		uc_base := base + ucontext_offset
		mut fpsimd := [fpsimd_state_size]u8{}
		C.vinix_aarch64_fpu_save(voidptr(&fpsimd[0]))
		unsafe {
			// siginfo_t: signo, errno, positive si_code, then si_addr. Linux
			// distinguishes an unmapped page from a permission-protected one.
			*&i32(info_base) = i32(which)
			*&i32(info_base + 8) = if timer_info.found {
				i32(timer_info.code)
			} else if fault_code != 0 {
				fault_code
			} else if synchronous && (fault_esr & 0x3f) >= 0x0c {
				2 // SEGV_ACCERR
			} else if synchronous {
				1 // SEGV_MAPERR (also the first positive code for other faults)
			} else {
				0
			}
			*&u64(info_base + 16) = fault_address
			if timer_info.found {
				*&i32(info_base + 20) = i32(timer_info.overrun)
				*&u64(info_base + 24) = timer_info.value
			}
			// A sent signal: si_code, si_pid and si_uid, and si_value when queued.
			if timer_info.sent && !synchronous {
				*&i32(info_base + 8) = i32(timer_info.code)
				*&i32(info_base + 16) = timer_info.pid
				*&u32(info_base + 20) = timer_info.uid
				*&u64(info_base + 24) = timer_info.value
			}
			if seccomp_info.pending {
				*&u32(info_base + 4) = seccomp_info.data
				*&i32(info_base + 8) = 1 // SYS_SECCOMP
				*&u64(info_base + 16) = seccomp_info.address
				*&u32(info_base + 24) = seccomp_info.syscall
				*&u32(info_base + 28) = proc.audit_arch_aarch64
			}

			// musl AArch64 ucontext_t offsets. The signal mask begins at 40;
			// its 128 bytes are followed by eight bytes of alignment before
			// mcontext at 176. The reserved extension records are 16-byte
			// aligned after pstate.
			// uc_stack saves the configured stack, not the live SS_ONSTACK flag.
			*&u64(uc_base + 16) = t.sigaltstack_sp
			*&u32(uc_base + 24) = if t.sigaltstack_size == 0 { u32(ss_disable) | (t.sigaltstack_flags & ss_autodisarm) } else { t.sigaltstack_flags }
			*&u64(uc_base + 32) = t.sigaltstack_size
			*&u64(uc_base + 40) = previous_mask
			*&u64(uc_base + 176) = fault_address
			C.memcpy(voidptr(uc_base + 184), context, 31 * sizeof(u64))
			*&u64(uc_base + 432) = context.sp
			*&u64(uc_base + 440) = context.pc
			*&u64(uc_base + 448) = context.pstate

			// fpsimd_context first, as Linux lays the records out: the
			// FPSR and FPCR, then the 32 vector registers.
			*&u32(uc_base + 464) = fpsimd_magic
			*&u32(uc_base + 468) = fpsimd_context_size
			*&u32(uc_base + 472) = *&u32(&fpsimd[512])
			*&u32(uc_base + 476) = *&u32(&fpsimd[516])
			C.memcpy(voidptr(uc_base + 480), &fpsimd[0], 512)
			// esr_context lets QEMU distinguish reads from writes without
			// decoding the faulting AArch64 instruction.
			*&u32(uc_base + 992) = 0x45535201
			*&u32(uc_base + 996) = 16
			*&u64(uc_base + 1000) = fault_esr
			// A zero header terminates the extension-record chain.
			*&u64(uc_base + 1008) = 0
		}

		pushed := usercopy.copy_to_user(signal_sp, frame.data, frame_size)
		unsafe { frame.free() }
		if !pushed {
			exit_with_fatal_signal(u8(sigsegv))
		}

		// The saved context retains the configuration; handler entry disarms it.
		if t.sigaltstack_flags & ss_autodisarm != 0 {
			t.sigaltstack_sp = 0
			t.sigaltstack_size = 0
			t.sigaltstack_flags = u32(ss_disable)
		}

		// Set up handler invocation
		t.gpr_state = *context
		t.gpr_state.sp = signal_sp
		t.gpr_state.pc = u64(handler)
		t.gpr_state.x30 = signal_restorer(t.process, &sigaction)
		t.gpr_state.x0 = u64(which)
		if wants_siginfo {
			t.gpr_state.x1 = signal_sp + info_offset
			t.gpr_state.x2 = signal_sp + ucontext_offset
		}

		enter_handler(mut t, context)
	}
	// else: no sigentry and no restorer — silently drop signal
}

// Deliver a fault raised by the current userspace instruction immediately.
// Unlike sendsig(), this must not enqueue the thread which is already running.
// The return value tells the exception path whether a usable handler replaced
// the faulting PC; otherwise the normal fatal handling still applies.
pub fn dispatch_sync_signal(context &cpulocal.GPRState, signal u8) bool {
	if signal == 0 || signal > 64 {
		return false
	}
	mut current_thread := proc.current_thread()
	// A CPU with no thread on it has nobody to signal. That should only reach
	// here through a kernel fault misread as a userspace one, but raising a
	// signal on a nil thread turns that mistake into a second fault inside the
	// report, which is how the first one stayed invisible.
	if current_thread == unsafe { nil } {
		return false
	}
	original_pc := context.pc
	katomic.bts(mut &current_thread.pending_signals, signal - 1)
	dispatch_a_signal_with_fault(context, signal, context.pc, 0, 0)
	return context.pc != original_pc
}

// Deliver a synchronous memory fault with the host address and ESR preserved
// for an SA_SIGINFO handler.
pub fn dispatch_sync_fault(context &cpulocal.GPRState, fault_address u64, fault_esr u64,
	signal u8, fault_code i32) bool {
	mut current_thread := proc.current_thread()
	if current_thread == unsafe { nil } {
		return false
	}
	original_pc := context.pc
	katomic.bts(mut &current_thread.pending_signals, signal - 1)
	dispatch_a_signal_with_fault(context, signal, fault_address, fault_esr, fault_code)
	return context.pc != original_pc
}

// Whether the thread is running on its alternate signal stack now, for
// sigaltstack(2) in signal.v.
fn thread_on_sigaltstack(t &proc.Thread, context voidptr) bool {
	if t.sigaltstack_flags & ss_autodisarm != 0 {
		return false
	}
	frame := unsafe { &cpulocal.GPRState(context) }
	return frame.sp > t.sigaltstack_sp && frame.sp - t.sigaltstack_sp <= t.sigaltstack_size
}

fn wants_altstack(t &proc.Thread, sigaction proc.SigAction, context &cpulocal.GPRState) bool {
	// SA_ONSTACK is 1 << 1 for Vinix and 1 << 27 for Linux.
	if sigaction.sa_flags & sa_onstack == 0 && sigaction.sa_flags & int(0x08000000) == 0 {
		return false
	}
	// Nesting onto an alternate stack already in use would overwrite the frame
	// the outer handler is standing on.
	// A nested sigreturn clears the bookkeeping flag while the outer handler
	// is still active. Use the interrupted user SP to preserve its frame.
	return t.sigaltstack_sp != 0 && t.sigaltstack_size != 0 && !thread_on_sigaltstack(t, context)
}

// Enter the handler by rewriting the exception frame that the syscall exit path
// is about to restore. Handing the thread to the scheduler instead only works
// while some other thread is runnable: a thread on its own would park in the
// idle loop still holding its run queue lock, where get_next_thread can never
// pick it back up, and the handler would never run.
fn enter_handler(mut t proc.Thread, context &cpulocal.GPRState) {
	mut frame := unsafe { &cpulocal.GPRState(context) }

	unsafe {
		*frame = t.gpr_state
	}
}

// Signal N lives in bit N-1 of the pending and blocked words, the same layout a
// userspace sigset_t uses. Keeping the two identical means masks can cross the
// syscall boundary untouched, and it leaves room for all 64 signals in a u64.
pub fn syscall_execve(_ voidptr, _path charptr, _argv &charptr, _envp &charptr) (u64, u64) {
	// This first marker intentionally precedes the user-pointer copy. The
	// launcher has already named the program in its own last message, and this
	// distinguishes a syscall-entry failure from a later ELF-loader failure.
	println('exec: syscall handler entered; copying user path')
	path := fs.user_path(_path) or {
		println('exec: ERROR copying user path')
		return errno.err, errno.get()
	}
	trace_gpu := path == gpu_desktop_executable
	gpu_exec_trace(trace_gpu, 'user path copied')
	gpu_exec_trace(trace_gpu, 'copying argument vector')
	reserve_exec_scratch() or { unsafe { path.free() }; return errno.err, errno.get() }
 defer { release_exec_scratch() }
 mut argv := exec_strings_from_user(u64(_argv), exec_total_max) or {
		unsafe { path.free() }
		return errno.err, errno.get()
	}
	gpu_exec_trace(trace_gpu, 'argument vector copied')
	gpu_exec_trace(trace_gpu, 'copying environment')
	envp := exec_strings_from_user(u64(_envp), exec_total_max - exec_strings_size(argv)) or {
		unsafe { path.free() }
		free_exec_strings(mut argv)
		return errno.err, errno.get()
	}
	gpu_exec_trace(trace_gpu, 'environment copied; entering ELF loader')

	// The path and both vectors are the exec's now, freed whether it works or
	// not. A failed exec is common: execvp() tries every directory in PATH.
	start_program(true, proc.current_directory_of(proc.current_thread().process), path, argv, envp,
		'', '', '') or { return errno.err, errno.get() }

	return errno.err, errno.get()
}

// With `execve` set, the exec owns `_path`, `argv` and `envp` and frees them
// whether it works or not; one that works never returns. The boot path that
// starts init passes `execve` unset and keeps them.
pub fn start_program(execve bool, dir &fs.VFSNode, _path string, argv []string, envp []string, stdin_path string, stdout_path string, stderr_path string) ?&proc.Process {
	mut mac_thread := proc.current_thread()
	mac_previous := mac_thread.mac_loading
	if execve { mac_thread.mac_loading = true }
	defer { mac_thread.mac_loading = mac_previous }
	// Chromium starts every child process by executing /proc/self/exe. The VFS
	// resolves that to this process's program, but the new process must record
	// where the program really is: keeping the literal path would make the
	// child's own /proc/self/exe point back at itself forever.
	prog_mount := unsafe { &lib.MountContext(C.vinix_stack_alloc(sizeof(lib.MountContext))) }
	parent := if execve {
		fs.parent_and_mount_for(fs.at_fdcwd, _path, prog_mount) or { free_exec_arguments(_path, argv, envp); return none }
	} else { unsafe { dir } }
	held := if execve { fs.retain_path_target_on_mount(parent, _path, true, prog_mount) }
		else { fs.retain_path_target_and_mount(parent, _path, prog_mount) } or {
		if execve { free_exec_arguments(_path, argv, envp) }
		return none
	}
	path := fs.resolve_self_reference(_path)
	if execve && path.str != _path.str && !argv.any(it.str == _path.str) {
		unsafe { _path.free() }
	}
	return start_program_node(execve, dir, held, prog_mount, path, argv, envp, stdin_path,
		stdout_path, stderr_path, false)
}

// What follows the first `prefix` bytes of an environment entry, as a view
// into it: nothing to free, and good only for as long as the entry is.
fn env_value(entry string, prefix int) string {
	return unsafe { tos(entry.str + prefix, entry.len - prefix) }
}

// Whether `entry` is `name` followed by `value`, without building that.
fn env_entry_is(entry string, name string, value string) bool {
	return entry.len == name.len + value.len && entry.starts_with(name)
		&& entry.ends_with(value)
}

// The part of exec that follows finding the program. execveat(2) on a
// descriptor comes here directly: a memfd has no name to be found by.
fn start_program_node(execve bool, dir &fs.VFSNode, held fs.PathTarget, prog_mount &lib.MountContext, path string, argv []string, envp []string, stdin_path string, stdout_path string, stderr_path string, description bool) ?&proc.Process {
	mut mac_thread := proc.current_thread()
	mac_previous := mac_thread.mac_loading
	if execve { mac_thread.mac_loading = true }
	defer { mac_thread.mac_loading = mac_previous }
	// What the caller names is subject to pledge(2) and unveil(2), a script's
	// interpreter included. What the kernel picks itself -- the ELF
	// interpreter, the x86 translator -- is not, as OpenBSD does not judge
	// ld.so.
	if execve && !fs.policy_check(held.node, proc.policy_exec) {
		failure := errno.get()
		fs.release_path_target(held)
		free_exec_arguments(path, argv, envp)
		errno.set(failure)
		return none
	}
	return load_program_node(execve, dir, held, prog_mount, path, argv, envp, stdin_path, stdout_path,
		stderr_path, description)
}

// Frees what an exec was handed when it fails, unless load_program_image()
// has handed that on to an interpreter or translator's exec, which frees it.
fn load_program_node(execve bool, dir &fs.VFSNode, held fs.PathTarget, prog_mount &lib.MountContext, path string, argv []string, envp []string, stdin_path string, stdout_path string, stderr_path string, description bool) ?&proc.Process {
	handed_on := unsafe { &bool(C.vinix_stack_alloc(sizeof(bool))) }
	unsafe { *handed_on = false }
	mut image := unsafe { &ExecImage(C.vinix_stack_alloc(sizeof(ExecImage))) }
	unsafe { *image = ExecImage{target: held} }
	defer { image.release() }
	process := load_program_image(execve, dir, mut image, prog_mount, path, argv, envp, stdin_path,
		stdout_path, stderr_path, handed_on, description) or {
		if execve && !unsafe { *handed_on } {
			free_exec_arguments(path, argv, envp)
		}
		return none
	}
	return process
}

fn load_program_image(execve bool, dir &fs.VFSNode, mut image ExecImage, prog_mount &lib.MountContext, path string, argv []string, envp []string, stdin_path string, stdout_path string, stderr_path string, handed_on &bool, description bool) ?&proc.Process {
 mut loading_thread := proc.current_thread()
 if loading_thread.exec_depth >= 8 { errno.set(errno.eloop); return none }
 loading_thread.exec_depth++
 defer { loading_thread.exec_depth-- }

	// A relative execveat retains its starting directory's route. Consult the
	// resolved attachment itself, including after a namespace copy; recursive
	// interpreters still use ordinary pathname policy.
	description_mount := description || (loading_thread.exec_depth == 1
		&& loading_thread.exec_descriptor != unsafe { nil })

	trace_gpu := execve && path == gpu_desktop_executable
	gpu_exec_trace(trace_gpu, 'resolved executable path')
	gpu_exec_trace(trace_gpu, 'opened executable node')
	// A program's interpreter is found from the root of the process that runs
	// it -- a container's, after pivot_root.
	caller := proc.current_thread().process
	root := fs.process_root(caller)
	mut prog := image.target.res
	if !stat.isreg(prog.stat.mode)
		|| (if description_mount { fs.raw_mount_flags(prog_mount) } else { fs.mount_flags(prog_mount) }) & fs.ms_noexec != 0 {
		errno.set(errno.eacces)
		return none
	}
	fs.check_exec_access(image.target)?
	gpu_exec_trace(trace_gpu, 'validated executable permissions')
	image.access.acquire(prog, true)?
	allow_wx := envp.contains('VINIX_ALLOW_WX=1')
	if allow_wx && !fs.wx_exec_allowed(prog_mount, description_mount) {
		errno.set(errno.eperm)
		return none
	}

	// Check for shebang before proceeding as if it was an ELF.
	mut shebang := unsafe { &char(C.vinix_stack_alloc(2)) }
	unsafe { shebang[0] = 0; shebang[1] = 0 }
	prog.read(0, shebang, 0, 2)?
	gpu_exec_trace(trace_gpu, 'read executable signature')
	if unsafe { shebang[0] } == char(`#`) && unsafe { shebang[1] } == char(`!`) {
		relative_name := !description && loading_thread.exec_depth == 1
			&& loading_thread.exec_descriptor != unsafe { nil }
		name_budget := if relative_name { u64(path.len) * 2 + 64 } else { u64(0) }
		if !grow_exec_scratch(exec_strings_size(argv) * 4 + u64(argv.len) * 256 + 4096 + name_budget) { return none }
  real_path, arg := parse_shebang(mut prog)?
		if loading_thread.exec_depth == 1 && exec_descriptor_cloexec() {
			// A valid script cannot outlive the descriptor naming it.
			free_exec_text(real_path)
			free_exec_text(arg)
			errno.set(errno.enoent)
			return none
		}
		// Room for the interpreter, its argument and the script. Clone each
		// borrowed string because this list outlives the original arguments.
		mut final_argv := []string{cap: argv.len + 2} @[freed]
		final_argv.flags |= .noslices
		final_argv << real_path.clone()
		if arg != '' {
			final_argv << arg.clone()
		}
		if relative_name {
			script_path := exec_relative_script_name(path) @[freed]
			final_argv << script_path.clone()
			free_exec_text(script_path)
		} else {
			final_argv << path.clone()
		}
		for i := 1; i < argv.len; i++ {
			final_argv << argv[i].clone()
		}
		free_exec_text(real_path)
		free_exec_text(arg)
		image.release()

		if execve {
			// The interpreter's exec frees final_argv and envp; the rest of
			// what this exec was handed goes now.
			unsafe {
				*handed_on = true
			}
			path_in_argv := argv.any(it.str == path.str)
			unsafe {
				if !path_in_argv {
					free_exec_text(path)
				}
				argv.free()
			}
			return start_program(true, dir, final_argv[0], final_argv, envp, stdin_path,
				stdout_path, stderr_path)
		}
		// Starting init, which keeps what it gave.
		process := start_program(false, dir, final_argv[0], final_argv, envp, stdin_path,
			stdout_path, stderr_path) or {
			unsafe { final_argv.free() }
			return none
		}
		unsafe { final_argv.free() }
		return process
	}

	// ARM64 cannot enter an x86 ELF directly. Re-exec it through the native
	// QEMU user-mode translator of its word size and a private x86 root. Doing
	// this in the kernel exec path also catches the helper programs Wine and
	// Steam start themselves, rather than only binaries launched through a
	// shell wrapper.
	architecture := elf.architecture(prog) or { return exec_format_error(err) }
	gpu_exec_trace(trace_gpu, 'validated ELF architecture')
	if architecture == elf.arch_x86_64 || architecture == elf.arch_i386 {
		mut translator := '/usr/bin/qemu-x86_64'
		mut guest_root := '/usr/libexec/vinix-x86_64/root'
		mut root_variable := 'VINIX_X86_64_ROOT='
		if architecture == elf.arch_i386 {
			translator = '/usr/bin/qemu-i386'
			guest_root = '/usr/libexec/vinix-i386/root'
			root_variable = 'VINIX_I386_ROOT='
		}
		// Looked up first: past it nothing can fail, and what this exec was
		// handed is handed on or freed below.
		translator_mount := unsafe { &lib.MountContext(C.vinix_stack_alloc(sizeof(lib.MountContext))) }
		translator_target := fs.retain_path_target_and_mount(root, translator, translator_mount)?
		mut translator_transferred := false
		defer { if !translator_transferred { fs.release_path_target(translator_target) } }
		// The environment can name another root, the way the shell launchers
		// let it: Steam runs in a glibc tree whose loader knows where its
		// libraries are. The default musl roots are told through
		// LD_LIBRARY_PATH. The values are views into envp's strings.
		mut own_root := false
		mut has_library_path := false
		mut library_path := ''
		mut i386_preload := ''
		mut x86_64_preload := ''
		for environment_entry in envp {
			if environment_entry.starts_with(root_variable)
				&& environment_entry.len > root_variable.len {
				guest_root = env_value(environment_entry, root_variable.len)
				own_root = true
			} else if environment_entry.starts_with('LD_LIBRARY_PATH=') {
				has_library_path = true
				library_path = env_value(environment_entry, 'LD_LIBRARY_PATH='.len)
			} else if environment_entry.starts_with('VINIX_I386_PRELOAD=') {
				i386_preload = env_value(environment_entry, 'VINIX_I386_PRELOAD='.len)
			} else if environment_entry.starts_with('VINIX_X86_64_PRELOAD=') {
				x86_64_preload = env_value(environment_entry, 'VINIX_X86_64_PRELOAD='.len)
			}
		}
		multiarch_root := own_root && envp.contains('VINIX_X86_MULTIARCH=1')
		guest_preload := if architecture == elf.arch_i386 { i386_preload } else { x86_64_preload }

		// Room for every option below, then the program's arguments. Clone
		// borrowed arguments and environment views; transfer newly built
		// strings to the lists. Each list owns everything its deep free releases.
		if !grow_exec_scratch((exec_strings_size(argv) + exec_strings_size(envp)) * 8 + u64(argv.len + envp.len) * 256 + 16384) { return none }
  mut translated_argv := []string{cap: argv.len + 24} @[freed]
 translated_argv.flags |= .noslices
		translated_argv << translator
		if architecture == elf.arch_x86_64 {
			translated_argv << '-B'
			translated_argv << '0x100000000'
		}
		translated_argv << '-L'
		translated_argv << guest_root.clone()
		if multiarch_root {
			// QEMU's -E edits the emulated process's environment without
			// making the native AArch64 translator load x86 libraries. A
			// multiarch root has both word sizes, so choose the right one
			// before the application or glibc can find native Vinix libs.
			mut multiarch := 'x86_64-linux-gnu'
			if architecture == elf.arch_i386 {
				multiarch = 'i386-linux-gnu'
			}
			mut library_text := unsafe { &lib.Text(C.vinix_stack_alloc(sizeof(lib.Text))) }
 unsafe { *library_text = lib.new_text(256) }
			library_text.add('LD_LIBRARY_PATH=')
			library_text.add(guest_root)
			library_text.add('/usr/lib/')
			library_text.add(multiarch)
			library_text.add_byte(`:`)
			library_text.add(guest_root)
			library_text.add('/lib/')
			library_text.add(multiarch)
			if library_path != '' {
				library_text.add_byte(`:`)
				library_text.add(library_path)
			}
			translated_argv << '-E'
			library_text_result := lib.finish_text(*library_text)
 translated_argv << library_text_result
			// Mesa opens DRI drivers itself rather than through the ELF loader.
			// Give the guest the driver directory of its own word size, or an
			// inherited native path can make it dlopen an AArch64 driver.
			mut drivers_text := unsafe { &lib.Text(C.vinix_stack_alloc(sizeof(lib.Text))) }
 unsafe { *drivers_text = lib.new_text(128) }
			drivers_text.add('LIBGL_DRIVERS_PATH=')
			drivers_text.add(guest_root)
			drivers_text.add('/usr/lib/')
			drivers_text.add(multiarch)
			drivers_text.add('/dri')
			translated_argv << '-E'
			drivers_text_result := lib.finish_text(*drivers_text)
 translated_argv << drivers_text_result
			if guest_preload != '' {
				// Each guest preload must match its word size and must never
				// reach the native translator.
				mut preload_text := unsafe { &lib.Text(C.vinix_stack_alloc(sizeof(lib.Text))) }
 unsafe { *preload_text = lib.new_text(guest_preload.len + 16) }
				preload_text.add('LD_PRELOAD=')
				preload_text.add(guest_preload)
				translated_argv << '-E'
				preload_text_result := lib.finish_text(*preload_text)
 translated_argv << preload_text_result
			}
		}
		// argv[0] is the caller's to choose, as it is for a native program:
		// a multicall binary or a script's `env bash` picks its behaviour by it.
		if argv.len > 0 && argv[0] != path {
			translated_argv << '-0'
			translated_argv << argv[0].clone()
		}
		translated_argv << path.clone()
		for i := 1; i < argv.len; i++ {
			translated_argv << argv[i].clone()
		}

		mut translated_envp := []string{cap: envp.len + 1} @[freed]
		for environment_entry in envp {
			if multiarch_root && (environment_entry.starts_with('LD_LIBRARY_PATH=')
				|| (guest_preload != '' && environment_entry.starts_with('LD_PRELOAD='))) {
				continue
			}
			translated_envp << environment_entry.clone()
		}
		if !own_root && !has_library_path {
			mut library_text := unsafe { &lib.Text(C.vinix_stack_alloc(sizeof(lib.Text))) }
 unsafe { *library_text = lib.new_text(2 * guest_root.len + 32) }
			library_text.add('LD_LIBRARY_PATH=')
			library_text.add(guest_root)
			library_text.add('/lib:')
			library_text.add(guest_root)
			library_text.add('/usr/lib')
			library_text_result := lib.finish_text(*library_text)
 translated_envp << library_text_result
		}

		if execve {
			// The translator's exec frees both lists. What this exec was
			// handed goes now, and with envp the views into it.
			unsafe {
				*handed_on = true
			}
			free_exec_arguments(path, argv, envp)
			image.release()
			translator_transferred = true
			return load_program_node(true, root, translator_target, translator_mount, translator, translated_argv,
				translated_envp, stdin_path, stdout_path, stderr_path, false)
		}
		// Starting init, which keeps what it gave.
		image.release()
		translator_transferred = true
		process := load_program_node(false, root, translator_target, translator_mount, translator, translated_argv,
			translated_envp, stdin_path, stdout_path, stderr_path, false) or {
			unsafe {
				translated_argv.free()
				translated_envp.free()
			}
			return none
		}
		unsafe {
			translated_argv.free()
			translated_envp.free()
		}
		return process
	}
	return load_native_program_image(execve, mut image, prog_mount, path, argv, envp,
		stdin_path, stdout_path, stderr_path, allow_wx)
}

// Interpreter recursion must not retain the native loader's large frame.
@[noinline]
fn load_native_program_image(execve bool, mut image ExecImage, prog_mount &lib.MountContext,
	path string, argv []string, envp []string, stdin_path string, stdout_path string,
	stderr_path string, allow_wx bool) ?&proc.Process {
	trace_gpu := execve && path == gpu_desktop_executable
	// personality(ADDR_NO_RANDOMIZE) in the exec'ing thread fixes the new layout.
	randomize := proc.exec_randomizes()
	root := fs.process_root(proc.current_thread().process)
	prog_node := image.target.node
	prog := image.target.res
	// QEMU's -E preload belongs to the emulated x86 process. Its children may
	// exec a native helper (for example Steam's /bin/sh uname wrapper), passing
	// that LD_PRELOAD along. Do not make the AArch64 loader open an x86 library.
	// A later x86 exec will receive the matching preload from the handoff above.
	mut program_envp := envp
	mut foreign_preload := ''
	for entry in envp {
		if entry.starts_with('LD_PRELOAD=') {
			foreign_preload = env_value(entry, 'LD_PRELOAD='.len)
			break
		}
	}
	mut omit_foreign_preload := false
	if foreign_preload != '' {
		for entry in envp {
			if env_entry_is(entry, 'VINIX_I386_PRELOAD=', foreign_preload)
				|| env_entry_is(entry, 'VINIX_X86_64_PRELOAD=', foreign_preload) {
				omit_foreign_preload = true
				break
			}
		}
	}
	if omit_foreign_preload {
  if !grow_exec_scratch(exec_strings_size(envp) * 4 + u64(envp.len) * 128 + 4096) { return none }
		// The filtered list owns clones; the original environment is freed
		// separately whether loading succeeds or fails.
		program_envp = []string{cap: envp.len} @[freed]
		for entry in envp {
			if !entry.starts_with('LD_PRELOAD=') {
				program_envp << entry.clone()
			}
		}
	}
	defer {
		if omit_foreign_preload {
			unsafe { program_envp.free() }
		}
	}

	gpu_exec_trace(trace_gpu, 'allocating replacement page map')
	mut new_pagemap := memory.new_user_pagemap(proc.kernel_owner())?
 mut map_transferred := false
 defer {
  if !map_transferred {
   saved_error := errno.get()
   mmap.delete_pagemap(mut new_pagemap) or {}
   errno.set(saved_error)
  }
 }
	mmap.retain_executable(mut new_pagemap, prog, voidptr(prog_node))?
	image.access.release()
	gpu_exec_trace(trace_gpu, 'allocated replacement page map')
	gpu_exec_trace(trace_gpu, 'loading program ELF segments')
	mut loaded_auxval := elf.Auxval{}
	mut ld_path := ''
 defer { free_exec_text(ld_path) }
	if trace_gpu {
		loaded_auxval, ld_path = elf.load_traced(new_pagemap, prog, 0, 'program', randomize) or {
			return exec_format_error(err)
		}
	} else {
		loaded_auxval, ld_path = elf.load_layout(new_pagemap, prog, 0, randomize) or { return exec_format_error(err) }
	}
	mut auxval := unsafe { &elf.Auxval(C.vinix_stack_alloc(sizeof(elf.Auxval))) }
	unsafe { *auxval = loaded_auxval }
	gpu_exec_trace(trace_gpu, 'program ELF segments loaded')

	mut entry_point := unsafe { nil }

	if ld_path == '' {
		entry_point = voidptr(auxval.at_entry)
		gpu_exec_trace(trace_gpu, 'using program entry point (no interpreter)')
	} else {
		gpu_exec_trace(trace_gpu, 'opening ELF interpreter')
		ld_mount := unsafe { &lib.MountContext(C.vinix_stack_alloc(sizeof(lib.MountContext))) }
		ld_target := fs.retain_path_target_and_mount(root, ld_path, ld_mount) or {
			failure := errno.get()

			errno.set(failure)
			return none
		}
		mut interpreter := unsafe { &ExecImage(C.vinix_stack_alloc(sizeof(ExecImage))) }
		unsafe { *interpreter = ExecImage{target: ld_target} }
		defer { interpreter.release() }
		ld := ld_target.res
		if !stat.isreg(ld.stat.mode)
			|| fs.mount_flags(ld_mount) & fs.ms_noexec != 0 {

			errno.set(errno.eacces)
			return none
		}
		fs.check_exec_access(ld_target) or {
			failure := errno.get()

			errno.set(failure)
			return none
		}
		interpreter.access.acquire(ld, true)?

		gpu_exec_trace(trace_gpu, 'choosing ELF interpreter load base')
		interpreter_base := elf.interpreter_load_base(randomize)
		gpu_exec_trace(trace_gpu, 'loading ELF interpreter segments')
		mut ld_auxval := elf.Auxval{}
		mut interp := ''
		if trace_gpu {
			ld_auxval, interp = elf.load_traced(new_pagemap, ld, interpreter_base,
				'interpreter', randomize) or {
				return exec_format_error(err)
			}
		} else {
			ld_auxval, interp = elf.load(new_pagemap, ld, interpreter_base) or {
				return exec_format_error(err)
			}
		}
		gpu_exec_trace(trace_gpu, 'ELF interpreter segments loaded')

		if interp != '' {
			free_exec_text(interp)
		}

		entry_point = voidptr(ld_auxval.at_entry)
		auxval.at_base = ld_auxval.at_base
		interpreter.release()
		if trace_gpu {
			C.kprintf(c'exec[gpu]: interpreter entry=0x%llx program entry=0x%llx\n', u64(entry_point),
				u64(auxval.at_entry))
		}


	}
	sigreturn_page := install_sigreturn_page(mut new_pagemap, randomize) or { return none }

	// Successful exec never returns through its defers. The interpreter
	// pathname is no longer needed once both images have loaded.
	free_exec_text(ld_path)
	ld_path = ''

	if execve == false {
		mut new_process := sched.new_process(unsafe { nil }, new_pagemap)?
  mut process_started := false
  defer {
   if !process_started {
    saved_error := errno.get()
    proc.lock_table()
    new_process.pagemap = unsafe { nil }
    proc.unlock_table()
    abandon_new_process(mut new_process)
    errno.set(saved_error)
   }
  }

		new_process.name = proc.process_name(path, new_process.pid)
		new_process.executable_path = fs.program_path(prog_node, path)
		proc.set_executable_fs(mut new_process, voidptr(prog_node), prog_mount)
		image.release()
		new_process.allow_wx = allow_wx
		new_process.sigreturn_page = sigreturn_page
		new_process.sigcookie = proc.new_sigcookie()

		stdin_node := fs.get_node(vfs_root, stdin_path, true)?
		stdin_handle := &file.Handle{
			resource: stdin_node.resource
			node:     stdin_node
			refcount: 1
		}
		stdin_fd := &file.FD{
			handle: stdin_handle
		}
		new_process.fds[0] = voidptr(stdin_fd)

		stdout_node := fs.get_node(vfs_root, stdout_path, true)?
		stdout_handle := &file.Handle{
			resource: stdout_node.resource
			node:     stdout_node
			refcount: 1
			flags:    resource.o_wronly
		}
		stdout_fd := &file.FD{
			handle: stdout_handle
		}
		new_process.fds[1] = voidptr(stdout_fd)

		stderr_node := fs.get_node(vfs_root, stderr_path, true)?
		stderr_handle := &file.Handle{
			resource: stderr_node.resource
			node:     stderr_node
			refcount: 1
			flags:    resource.o_wronly
		}
		stderr_fd := &file.FD{
			handle: stderr_handle
		}
		new_process.fds[2] = voidptr(stderr_fd)
		proc.set_command_line(mut new_process, argv)?
		mut started := false
		defer { if !started { proc.clear_command_line(mut new_process) } }

		sched.new_user_thread(new_process, true, entry_point, unsafe { nil }, 0, argv,
			program_envp, auxval, true)?
		started = true
 process_started = true
 map_transferred = true

		return new_process
	} else {
		mut t := proc.current_thread()
		mut curr_process := t.process
		gpu_exec_trace(trace_gpu, 'beginning process image replacement')
		// Named before the close-on-exec descriptors go: fexecve() runs one.
		command := proc.prepare_command_line(curr_process.kernel_owner, argv)?
  program_path := fs.program_path(prog_node, path)
  mut command_transferred := false
  defer { if !command_transferred { proc.discard_command_line(command) } }

		// Every other thread has to be gone before the address space they are
		// running in is replaced -- and before the close-on-exec descriptors
		// go, as on Linux: a sibling unwinding a syscall still reaches the
		// descriptor it was called on.
		gpu_exec_trace(trace_gpu, 'stopping sibling threads')
		kill_sibling_threads(mut curr_process, t)
		begin_exec_signals(mut curr_process, t)
		gpu_exec_trace(trace_gpu, 'sibling threads stopped')

		// Close O_CLOEXEC file descriptors before exec.
		// This is critical for pipe EOF detection: popen creates pipes
		// with O_CLOEXEC, and leaked FDs prevent pipe refcount from
		// reaching 1, blocking EOF on reads.
		gpu_exec_trace(trace_gpu, 'scanning close-on-exec descriptors')
		for i := 0; i < curr_process.fds.len; i++ {
			fd_ptr := unsafe { &file.FD(curr_process.fds[i]) }
			if fd_ptr == unsafe { nil } {
				continue
			}
			if fd_ptr.flags & resource.o_cloexec != 0 {
				file.fdnum_close(curr_process, i, true) or {}
			}
		}
		// This thread never returns to userspace to pay for what those closes
		// changed; the new program's thread starts there.
		flush_owed_sync()
		gpu_exec_trace(trace_gpu, 'closed close-on-exec descriptors')
		gpu_exec_trace(trace_gpu, 'removing process timers')
		posixtimer.remove_process_timers(curr_process)
		gpu_exec_trace(trace_gpu, 'process timers removed')

		// PI waiters in surviving CLONE_VM processes still address the old map.
		futex.release_pi_owner(t, t.process.pagemap)

		// Swapped under the process table lock, which cgroup memory accounting
		// and /proc hold while they walk a process' page map: the old one is
		// freed below.
		proc.lock_table()
		mut old_pagemap := curr_process.pagemap
		proc.preserve_peak_rss(curr_process, old_pagemap)
		proc.forget_cgroup_memory_locked(mut curr_process)
		curr_process.pagemap = new_pagemap
 map_transferred = true
		proc.dumpability_after_exec(mut curr_process)
		proc.unlock_table()

		// The copies fork made are replaced, not kept alongside.
		new_name := proc.process_name(path, curr_process.pid) @[freed]
		// Procfs readers borrow either string while holding the table lock.
		// Publish and reclaim the pair only after those readers finish.
		proc.lock_table()
		unsafe {
			curr_process.name.free()
			curr_process.executable_path.free()
		}
		curr_process.name = new_name
		curr_process.executable_path = program_path
		proc.unlock_table()
		proc.install_command_line(mut curr_process, command)
  command_transferred = true
		proc.set_executable_fs(mut curr_process, voidptr(prog_node), prog_mount)
		image.release()
		// The replacement mappings now own their inode references, and the
		// executable node is recorded before its final descriptor goes.
		release_exec_descriptor(mut t)
		curr_process.allow_wx = allow_wx
		curr_process.sigreturn_page = sigreturn_page
		// Frames the old program was given must not return into the new one.
		curr_process.sigcookie = proc.new_sigcookie()
		// execve recomputes the capability sets from the new credentials and
		// the bounding set, which is how a container's root ends up with only
		// the capabilities its runtime left it.
		proc.capabilities_after_exec(mut curr_process)
		proc.mac_after_exec(mut curr_process)
		// The new program runs under the execpromises, or unpledged.
		proc.pledge_after_exec(mut curr_process)
		gpu_exec_trace(trace_gpu, 'installed replacement process metadata')

		gpu_exec_trace(trace_gpu, 'switching CPU to kernel page map')
		kernel_pagemap.switch_to()
		gpu_exec_trace(trace_gpu, 'switched CPU to kernel page map')
		// Exec retains the calling task's accounting even though Vinix builds
		// a replacement Thread. Finish its old-process CPU turn before detach.
		proc.charge_cpu_time(mut t, proc.cpu_time_now_ns())
		proc.pause_task_perf_clock_for_exec(mut t)
		inherited_usage := t.usage
		inherited_user_ns := t.cpu_user_ns
		inherited_system_ns := t.cpu_system_ns
		inherited_nice := proc.nice_value(t)
		t.process = kernel_process
		gpu_exec_trace(trace_gpu, 'detached execve thread from old process')

		gpu_exec_trace(trace_gpu, 'deleting old process page map')
		if trace_gpu {
			mmap.delete_pagemap_traced(mut old_pagemap) or {
				if omit_foreign_preload { unsafe { program_envp.free() } }
				free_exec_arguments(path, argv, envp)
				abort_exec(mut curr_process, mut t)
			}
		} else {
			mmap.delete_pagemap(mut old_pagemap) or {
				if omit_foreign_preload { unsafe { program_envp.free() } }
				free_exec_arguments(path, argv, envp)
				abort_exec(mut curr_process, mut t)
			}
		}
		gpu_exec_trace(trace_gpu, 'old process page map deleted')

		curr_process.thread_stack_top = elf.initial_stack_top(randomize)
		curr_process.mmap_anon_non_fixed_base = elf.initial_mmap_base(randomize)
		curr_process.layout_fixed = !randomize
		// The new program has no break yet; its first brk() reserves the arena
		// in the address space it now has.
		complete_vfork(mut curr_process)

		curr_process.threads_lock.acquire()
		curr_process.threads.clear()
		curr_process.threads_lock.release()
		gpu_exec_trace(trace_gpu, 'reset process thread metadata')

		// The program that comes out of exec has one thread and it is the group
		// leader, so it takes over the pid as its tid. Anything else this
		// thread was holding goes back to the namespace.
		// The program keeps the scheduling policy of the thread that execs it.
		// `chrt -f 50 ./program` is one process: it gives itself the priority
		// and then becomes the program that was meant to have it. Installed
		// before the thread is enqueued, so it is never picked up as an
		// ordinary thread first.
		inherited_sched := t.sched
		gpu_exec_trace(trace_gpu, 'building replacement user thread and stack')
		mut new_thread := sched.new_user_thread(curr_process, true, entry_point, unsafe { nil },
			0, argv, program_envp, auxval, false) or {
			if omit_foreign_preload { unsafe { program_envp.free() } }
			free_exec_arguments(path, argv, envp)
			abort_exec(mut curr_process, mut t)
		}
		if t.tid != curr_process.pid {
			proc.free_tid(t.tid)
		}
		if trace_gpu {
			C.kprintf(c'exec[gpu]: replacement thread built pc=0x%llx sp=0x%llx tid=%lld\n',
				u64(new_thread.gpr_state.pc), u64(new_thread.gpr_state.sp), i64(new_thread.tid))
		}
		new_thread.usage = inherited_usage
		new_thread.cpu_user_ns = inherited_user_ns
		new_thread.cpu_system_ns = inherited_system_ns
		new_thread.cpu_time_ns = inherited_user_ns + inherited_system_ns
		proc.transfer_task_perf_clock(mut t, mut new_thread)
		new_thread.sched_nice_override = inherited_nice
		new_thread.sched_has_nice_override = true
		proc.set_thread_sched_params_with_util(new_thread.tid, inherited_sched, true)
		new_thread.timer_slack_ns = katomic.load(&t.timer_slack_ns)
		proc.carry_io_context(mut new_thread, t)
		new_thread.personality = proc.exec_personality(t)
		new_thread.numa_policy = t.numa_policy
		new_thread.numa_interleave = t.numa_interleave
		gpu_exec_trace(trace_gpu, 'inherited scheduler parameters')
		// exec keeps blocked and ignored signals, as the x86 handoff does.
		new_thread.masked_signals = t.masked_signals
		for i := 0; i < t.sigactions.len; i++ {
			if t.sigactions[i].sa_sigaction == sig_ign {
				new_thread.sigactions[i].sa_sigaction = sig_ign
			}
		}
		if trace_gpu {
			gpu_exec_trace(trace_gpu, 'disabling interrupts for atomic same-CPU handoff')
			cpu.interrupt_toggle(false)
			gpu_exec_trace(trace_gpu, 'handoff interrupts disabled')
		}
		enqueued := finish_exec_signals(mut curr_process, mut new_thread, t, trace_gpu)
		if enqueued {
			gpu_exec_trace(trace_gpu, 'replacement thread enqueued')
		} else {
			gpu_exec_trace(trace_gpu, 'ERROR: replacement thread enqueue failed')
		}

		// This never returns, so neither the caller nor the defer above frees
		// what the exec was handed.
		if omit_foreign_preload {
			unsafe { program_envp.free() }
		}
		free_exec_arguments(path, argv, envp)
  release_exec_scratch()
		gpu_exec_trace(trace_gpu, 'retiring original execve thread')
		if trace_gpu {
			sched.dequeue_and_die_traced()
		}
		sched.dequeue_and_die()
	}
}



// execveat(dirfd, path, argv, envp, flags): execve relative to a directory
// descriptor. AT_EMPTY_PATH with an empty path runs the descriptor itself,
// which is what fexecve(3) is built from.
pub fn syscall_execveat(_ voidptr, dirfd int, _path charptr, _argv &charptr, _envp &charptr, flags int) (u64, u64) {
	mut mac_thread := proc.current_thread()
	mac_previous := mac_thread.mac_loading
	mac_thread.mac_loading = true
	defer { mac_thread.mac_loading = mac_previous }
	defer { release_exec_descriptor(mut mac_thread) }
	mut process := proc.current_thread().process

	path := fs.user_path(_path) or { return errno.err, errno.get() }
	// Both syscall arguments are C ints; unused register bits are not input.
	call_dirfd := int(i32(dirfd))
	call_flags := int(u32(flags))
	if path.len == 0 && call_flags & fs.at_empty_path == 0 {
		unsafe { path.free() }
		return errno.err, errno.enoent
	}
	if call_flags & ~(fs.at_empty_path | fs.at_symlink_nofollow) != 0 {
		unsafe { path.free() }
		return errno.err, errno.einval
	}
	description := path.len == 0

	mut directory := &fs.VFSNode(unsafe { nil })
	mut target := path

	mut direct_target := fs.PathTarget{}
	mut target_transferred := false
	defer { if !target_transferred { fs.release_path_target(direct_target) } }
	direct_mount := unsafe { &lib.MountContext(C.vinix_stack_alloc(sizeof(lib.MountContext))) }
	lib.copy_mount_context(direct_mount, unsafe { nil })
	if path.len == 0 {
		// The descriptor's name below takes the empty path's place.
		unsafe { path.free() }
		// Run the descriptor's image with its actual mount route. A relative
		// shebang interpreter is resolved from cwd, as for ordinary execve.
		mut fd := file.fd_from_fdnum(process, call_dirfd) or { return errno.err, errno.ebadf }
		mac_thread.exec_descriptor = voidptr(fd)
		fd.handle.mac_check(proc.mac_execute) or { return errno.err, errno.get() }
		node := unsafe { &fs.VFSNode(fd.handle.node) }
		lib.copy_mount_context(direct_mount, &fd.handle.mount)
		if node == unsafe { nil } {
			return errno.err, errno.eacces
		}
		direct_target = fs.pin_path_target(node, fd.handle.resource)
		directory = if node.parent != unsafe { nil } {
			node.parent
		} else {
			unsafe { &fs.VFSNode(proc.current_directory_of(process)) }
		}
		mut name := unsafe { &lib.Text(C.vinix_stack_alloc(sizeof(lib.Text))) }
  unsafe { *name = lib.new_text(32) }
		name.add('/proc/self/fd/')
		name.add_decimal(i64(call_dirfd))
		target = lib.finish_text(*name)
	} else {
		if path[0] != `/` && call_dirfd != fs.at_fdcwd {
			// Keep the same directory for lookup and the interpreter's name.
			mut fd := file.fd_from_fdnum(process, call_dirfd) or {
				unsafe { path.free() }
				return errno.err, errno.ebadf
			}
			mac_thread.exec_descriptor = voidptr(fd)
			mac_thread.exec_descriptor_number = call_dirfd
			if !stat.isdir(fd.handle.resource.stat.mode) || fd.handle.node == unsafe { nil } {
				unsafe { path.free() }
				return errno.err, errno.enotdir
			}
			directory = unsafe { &fs.VFSNode(fd.handle.node) }
			lib.copy_mount_context(direct_mount, &fd.handle.mount)
		} else {
			directory = fs.parent_and_mount_for(call_dirfd, path, direct_mount) or {
				unsafe { path.free() }
				return errno.err, errno.get()
			}
		}
		direct_target = fs.retain_path_target_on_mount(directory, path, call_flags & fs.at_symlink_nofollow == 0, direct_mount) or {
			unsafe { path.free() }
			return errno.err, errno.get()
		}
	}

	// A final link left by NOFOLLOW (or an O_PATH link description) is ELOOP.
	if direct_target.node != unsafe { nil } && stat.islnk(direct_target.res.stat.mode) {
		unsafe { target.free() }
		return errno.err, errno.eloop
	}

	reserve_exec_scratch() or { unsafe { target.free() }; return errno.err, errno.get() }
 defer { release_exec_scratch() }
 mut argv := exec_strings_from_user(u64(_argv), exec_total_max) or {
		unsafe { target.free() }
		return errno.err, errno.get()
	}
	envp := exec_strings_from_user(u64(_envp), exec_total_max - exec_strings_size(argv)) or {
		unsafe { target.free() }
		free_exec_strings(mut argv)
		return errno.err, errno.get()
	}

	// The path and both vectors are the exec's now, freed whether it works or
	// not.
	if direct_target.node != unsafe { nil } {
		target_transferred = true
		start_program_node(true, directory, direct_target, direct_mount, target, argv, envp, '', '', '', description) or {
			return errno.err, errno.get()
		}
		return errno.err, errno.get()
	}
	start_program(true, directory, target, argv, envp, '', '', '') or {
		return errno.err, errno.get()
	}

	return errno.err, errno.get()
}
