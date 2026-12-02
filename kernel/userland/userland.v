module userland

import fs
import futex
import memory
import memory.mmap
import elf
import sched
import file
import posixtimer
import proc
import x86.cpu.local as cpulocal
import x86.cpu
import x86.gdt
import katomic
import event
import event.eventstruct
import errno
import lib
import strings
import resource
import term
import usercopy
import stat

// Only condition/status bits that userspace can normally change may cross the
// sigreturn boundary. In particular, IOPL, NT, VM, VIF and VIP must never be
// restored from an untrusted signal frame. IF is forced on so a forged frame
// cannot pin a CPU with interrupts disabled.
const amd64_sigreturn_rflags_mask = cpu.rflags_cf | cpu.rflags_pf | cpu.rflags_af |
	cpu.rflags_zf | cpu.rflags_sf | cpu.rflags_tf | cpu.rflags_df | cpu.rflags_of |
	cpu.rflags_rf | cpu.rflags_id

const amd64_sigreturn_rflags_fixed = cpu.rflags_fixed | cpu.rflags_if

fn valid_sigreturn_context(context &cpulocal.GPRState) bool {
	user_limit := memory.user_address_limit()
	return context.rip != 0 && context.rip < user_limit && context.rsp != 0
		&& context.rsp < user_limit
}

// `cs` and `ss` are the frame's; `live` is the rt_sigreturn syscall's own
// frame. As on Linux, the code and stack segments come from the signal frame,
// so that a handler that interrupted 32-bit code goes back to it, with
// privilege 3 whatever the frame says: one this CPU's GDT or LDT does not
// have is refused on the way back, with a SIGSEGV (see interrupt_return()).
// 64-bit code gets the usual stack segment for one that is no use, as Linux's
// force_valid_ss() gives it. DS and ES are not in the frame and stay as they
// are.
fn sanitize_sigreturn_context(mut context cpulocal.GPRState, cs u16, ss u16, live &cpulocal.GPRState) {
	context.cs = u64(cs | 3)
	context.ss = u64(ss | 3)
	if context.cs == u64(gdt.user_code_selector) && context.ss != u64(gdt.user_data_selector)
		&& !sched.user_frame_segments_ok(&context) {
		context.ss = u64(gdt.user_data_selector)
	}
	context.ds = live.ds
	context.es = live.es
	context.rflags = (context.rflags & amd64_sigreturn_rflags_mask) | amd64_sigreturn_rflags_fixed
}

@[noreturn]
fn resume_sigreturn(context cpulocal.GPRState, old_mask u64) {
	mut t := unsafe { proc.current_thread() }

	asm volatile amd64 {
		cli
	}

	t.gpr_state = context
	t.masked_signals = old_mask & ~unblockable_mask()

	// A signal the restored mask lets through runs now, as on arm64, whose
	// rt_sigreturn goes back through the syscall exit: one that had waited
	// for the handler to finish was otherwise left for the next syscall.
	mut resumed := context
	dispatch_a_signal(&resumed)

	sched.resume_saved_context()

	for {}
}

// A syscall that a signal interrupted before it had done anything returns
// ERESTARTSYS. Rewind to the SYSCALL so that it runs again once the signal
// has been dealt with, as Linux and arm64 do: Go relies on SA_RESTART for
// calls it does not retry itself, while its runtime preempts goroutines with
// SIGURG. The signal dispatched next takes the rewind back if its handler was
// installed without SA_RESTART.
pub fn prepare_syscall_restart(context &cpulocal.GPRState) {
	mut ctx := unsafe { context }
	mut t := proc.current_thread()
	nr := i32(t.restart_nr)
	job_ipc := ctx.rax == u64(-i64(errno.eintr)) && (nr == 69 || nr == 70)
		&& job_wake_restarts_syscall(t)
	if ctx.rax != u64(-i64(proc.interrupted_errno)) && !job_ipc { return }
	ctx.rax = t.restart_nr
	// SYSCALL is two bytes long, and SYSRET returns to rcx.
	ctx.rip -= 2
	ctx.rcx = ctx.rip
	t.restarting_syscall = true
}

// An interrupt returning to userspace sends `t` into the kernel for an
// unblocked signal, a pending exit, or a process stop that must park it.
fn owes_async_work(t &proc.Thread) bool {
	if katomic.load(&t.must_exit) || owes_job_stop(t) {
		return true
	}
	pending := proc.pending_signals(t)
	return pending & ~t.masked_signals != 0 || pending & unblockable_mask() != 0
}

// An interrupt, the scheduler's included, is about to return to `frame`, the
// thread in userspace. A signal that is pending for it now, or an exit a
// sibling asked for, has to be dealt with there and then, as on arm64: a loop
// that makes no syscalls is otherwise never interrupted, and cannot even be
// killed. That cannot be done on the stack interrupts run on, which belongs
// to the CPU and must not block; so the frame is pointed at
// async_signal_entry() on the thread's own kernel stack, which is idle while
// the thread is in userspace, and the thread goes on from there.
//
// So is a thread whose code or stack segment its LDT no longer describes --
// another thread took the entry away -- or whose instruction pointer is past
// the end of its code segment: the IRETQ would fault in the kernel. It is
// sent to take the SIGSEGV Linux gives it for that.
//
// `thread` is the one `frame` belongs to: the scheduler calls this before GS
// finds it.
pub fn interrupt_return(thr &proc.Thread, frame &cpulocal.GPRState) {
	mut t := unsafe { thr }
	if !sched.user_frame_segments_ok(frame) {
		enter_kernel(mut t, frame, voidptr(bad_segment_entry))
		return
	}
	if t.process == unsafe { nil } || !owes_async_work(t) {
		return
	}
	enter_kernel(mut t, frame, voidptr(async_signal_entry))
}

// Point `frame`, the thread `t` in userspace, at `entry` in the kernel, on
// the thread's own stack, with what it interrupted in async_context.
fn enter_kernel(mut t proc.Thread, frame &cpulocal.GPRState, entry voidptr) {
	mut f := unsafe { frame }
	t.async_context = *f
	f.rip = u64(entry)
	f.cs = u64(gdt.kernel_code_selector)
	f.ss = u64(gdt.kernel_data_selector)
	f.ds = u64(gdt.kernel_data_selector)
	f.es = u64(gdt.kernel_data_selector)
	// As if called: the return address slot a function expects to find.
	f.rsp = t.kernel_stack - 8
	f.rflags = cpu.rflags_fixed
}

// Where interrupt_return() sends a thread whose code or stack segment is gone,
// with the frame it could not go back to in async_context: a SIGSEGV, as for
// any other fault, which kills it when nothing handles it.
@[noreturn]
fn bad_segment_entry() {
	mut t := proc.current_thread()
	mut context := t.async_context
	sendsig(t, u8(sigsegv))
	dispatch_signal(&context, sigsegv, 128, 0, false) // SI_KERNEL
	exit_with_fatal_signal(u8(sigsegv))
}

// Where interrupt_return() sends a thread, in the kernel on its own stack,
// with what it interrupted in async_context.
@[noreturn]
fn async_signal_entry() {
	mut t := proc.current_thread()
	mut context := t.async_context
	exit_if_told_to()
	// A stopped thread can finish an IRQ's kernel frame. Park on its own
	// stack before that frame can return to userspace again.
	sched.park_for_cgroup()
	exit_if_told_to()
	dispatch_a_signal(&context)
	// Nothing was delivered after all: go back where the thread was.
	t.gpr_state = context
	sched.resume_saved_context()
	for {}
}

fn dispatch_signal(context &cpulocal.GPRState, info_signum int, info_code int, info_addr u64,
	hardware_fault bool) {
	job_boundary()
	mut t := unsafe { proc.current_thread() }
	restarting := t.restarting_syscall
	t.restarting_syscall = false
	which, shared := take_pending_signal(mut t)

	if which == -1 {
		return
	}

	dispatch_linux_signal(context, which, info_signum, info_code, info_addr, restarting, shared, hardware_fault)
}

// Dispatch a signal to _self_, this is called from the scheduler or at the
// end of syscalls.
pub fn dispatch_a_signal(context &cpulocal.GPRState) {
	dispatch_signal(context, 0, 0, 0, false)
}

// Synchronous CPU faults carry information that Wine's exception dispatcher
// reads from siginfo and ucontext.
pub fn dispatch_hardware_fault(context &cpulocal.GPRState, signal int, code int, addr u64) {
	dispatch_signal(context, signal, code, addr, true)
}

pub fn syscall_execve(_ voidptr, _path charptr, _argv &charptr, _envp &charptr) (u64, u64) {
	path := fs.user_path(_path) or { return errno.err, errno.get() }
	reserve_exec_scratch() or { unsafe { path.free() }; return errno.err, errno.get() }
 defer { release_exec_scratch() }
 mut argv := exec_strings_from_user(u64(_argv), exec_total_max) or {
		unsafe { path.free() }
		return errno.err, errno.get()
	}
	envp := exec_strings_from_user(u64(_envp), exec_total_max - exec_strings_size(argv)) or {
		unsafe { path.free() }
		free_exec_strings(mut argv)
		return errno.err, errno.get()
	}

	// The path and both vectors are the exec's now, freed whether it works or
	// not. A failed exec is common: execvp() tries every directory in PATH.
	start_program(true, proc.current_directory_of(proc.current_thread().process), path, argv,
		envp, '', '', '') or { return errno.err, errno.get() }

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

// The part of exec that follows finding the program. execveat(2) on a
// descriptor comes here directly: a memfd has no name to be found by. What an
// exec was handed is freed here when it fails, unless load_program_image()
// has handed it on to a script interpreter's exec, which frees it.
fn start_program_node(execve bool, dir &fs.VFSNode, held fs.PathTarget, prog_mount &lib.MountContext, path string, argv []string, envp []string, stdin_path string, stdout_path string, stderr_path string, description bool) ?&proc.Process {
	mut mac_thread := proc.current_thread()
	mac_previous := mac_thread.mac_loading
	if execve { mac_thread.mac_loading = true }
	defer { mac_thread.mac_loading = mac_previous }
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

	// The program, or a script's interpreter, is subject to pledge(2) and
	// unveil(2); the ELF interpreter the kernel loads for it is not.
	prog_node := image.target.node
	if execve && !fs.policy_check(prog_node, proc.policy_exec) {
		return none
	}
	mut prog := image.target.res
	if !stat.isreg(prog.stat.mode)
		|| (if description_mount { fs.raw_mount_flags(prog_mount) } else { fs.mount_flags(prog_mount) }) & fs.ms_noexec != 0 {
		errno.set(errno.eacces)
		return none
	}
	fs.check_exec_access(image.target)?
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

	// Only x86-64 programs run here. arm64 hands x86 programs to a
	// translator; there is none for the other way round, and no 32-bit
	// support, so anything else is not an executable to this machine.
	architecture := elf.architecture(prog) or { return exec_format_error(err) }
	if architecture != elf.arch_x86_64 {
		errno.set(errno.enoexec)
		return none
	}

	return load_native_program_image(execve, mut image, prog_mount, path, argv, envp,
		stdin_path, stdout_path, stderr_path, allow_wx)
}

// Interpreter recursion must not retain the native loader's large frame.
@[noinline]
fn load_native_program_image(execve bool, mut image ExecImage, prog_mount &lib.MountContext,
	path string, argv []string, envp []string, stdin_path string, stdout_path string,
	stderr_path string, allow_wx bool) ?&proc.Process {
	prog_node := image.target.node
	prog := image.target.res
	// personality(ADDR_NO_RANDOMIZE) in the exec'ing thread fixes the new layout.
	randomize := proc.exec_randomizes()
	// Made after the shebang check: a script never used it, and lost it.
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

	loaded_auxval, loaded_path := elf.load_layout(new_pagemap, prog, 0, randomize) or { return exec_format_error(err) }
	mut auxval := unsafe { &elf.Auxval(C.vinix_stack_alloc(sizeof(elf.Auxval))) }
	unsafe { *auxval = loaded_auxval }
	mut ld_path := loaded_path
 defer { free_exec_text(ld_path) }

	mut entry_point := unsafe { nil }

	if ld_path == '' {
		entry_point = voidptr(auxval.at_entry)
	} else {
		// Found from the root of the process that runs it -- a container's,
		// after pivot_root -- as on arm64.
		ld_mount := unsafe { &lib.MountContext(C.vinix_stack_alloc(sizeof(lib.MountContext))) }
		ld_target := fs.retain_path_target_and_mount(fs.process_root(proc.current_thread().process), ld_path, ld_mount) or {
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

		ld_auxval, interp := elf.load(new_pagemap, ld, elf.interpreter_load_base(randomize)) or {
			return exec_format_error(err)
		}

		if interp != '' {
			free_exec_text(interp)
		}

		entry_point = voidptr(ld_auxval.at_entry)
		auxval.at_base = ld_auxval.at_base
		interpreter.release()


	}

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
			envp, auxval, true)?
		started = true
 process_started = true
 map_transferred = true

		return new_process
	} else {
		mut t := proc.current_thread()
		mut process := t.process
		// Named before the close-on-exec descriptors go: fexecve() runs one.
		command := proc.prepare_command_line(process.kernel_owner, argv)?
  program_path := fs.program_path(prog_node, path)
  mut command_transferred := false
  defer { if !command_transferred { proc.discard_command_line(command) } }

		// Every other thread has to be gone before the address space it runs
		// in is replaced, and before the close-on-exec descriptors go. POSIX
		// timers do not survive an exec either.
		kill_sibling_threads(mut process, t)
		begin_exec_signals(mut process, t)
		posixtimer.remove_process_timers(process)

		// Close the O_CLOEXEC descriptors, as execve(2) promises. A pipe end
		// that survived the exec would keep its reader from ever seeing end
		// of file: posix_spawn() and Python's subprocess learn that the
		// child's exec worked from exactly that end of file. The table stops
		// growing with the other threads gone.
		for i := 0; i < process.fds.len; i++ {
			fd_ptr := unsafe { &file.FD(process.fds[i]) }
			if fd_ptr == unsafe { nil } {
				continue
			}
			if fd_ptr.flags & resource.o_cloexec != 0 {
				file.fdnum_close(process, i, true) or {}
			}
		}
		// This thread never returns to userspace to pay for what those closes
		// changed; the new program's thread starts there.
		flush_owed_sync()

		// PI waiters in surviving CLONE_VM processes still address the old map.
		futex.release_pi_owner(t, t.process.pagemap)

		// Swapped under the process table lock, which cgroup memory accounting
		// and /proc hold while they walk a process' page map: the old one is
		// freed below.
		proc.lock_table()
		mut old_pagemap := process.pagemap
		proc.preserve_peak_rss(process, old_pagemap)
		proc.forget_cgroup_memory_locked(mut process)
		process.pagemap = new_pagemap
 map_transferred = true
		proc.dumpability_after_exec(mut process)
		proc.unlock_table()
		// The LDT goes with the program, as on Linux; the new thread's TLS
		// descriptors start empty.
		sched.drop_ldt(mut process)

		// The copies fork made are replaced, not kept alongside.
		new_name := proc.process_name(path, process.pid) @[freed]
		// Procfs readers borrow either string while holding the table lock.
		// Publish and reclaim the pair only after those readers finish.
		proc.lock_table()
		unsafe {
			process.name.free()
			process.executable_path.free()
		}
		process.name = new_name
		// /proc/self/exe leads to the program's node, as on arm64, so that it
		// names the file wherever the exec found it -- by a relative path, or
		// through a descriptor.
		process.executable_path = program_path
		proc.unlock_table()
		proc.install_command_line(mut process, command)
  command_transferred = true
		proc.set_executable_fs(mut process, voidptr(prog_node), prog_mount)
		image.release()
		// The replacement mappings now own their inode references, and the
		// executable node is recorded before its final descriptor goes.
		release_exec_descriptor(mut t)
		process.allow_wx = allow_wx
		// execve recomputes the capability sets from the new credentials and
		// the bounding set, which is how a container's root ends up with only
		// the capabilities its runtime left it.
		proc.capabilities_after_exec(mut process)
		proc.mac_after_exec(mut process)
		// The new program runs under the execpromises, or unpledged.
		proc.pledge_after_exec(mut process)
		// Frames the old program was given must not return into the new one.
		process.sigcookie = proc.new_sigcookie()

		kernel_pagemap.switch_to()
		// Exec retains the calling task's accounting even though Vinix builds
		// a replacement Thread. Finish its old-process CPU turn before detach.
		proc.charge_cpu_time(mut t, proc.cpu_time_now_ns())
		proc.pause_task_perf_clock_for_exec(mut t)
		inherited_usage := t.usage
		inherited_user_ns := t.cpu_user_ns
		inherited_system_ns := t.cpu_system_ns
		inherited_nice := proc.nice_value(t)
		t.process = kernel_process

		mmap.delete_pagemap(mut old_pagemap) or {
			free_exec_arguments(path, argv, envp)
			abort_exec(mut process, mut t)
		}

		process.thread_stack_top = elf.initial_stack_top(randomize)
		process.mmap_anon_non_fixed_base = elf.initial_mmap_base(randomize)
		process.layout_fixed = !randomize
		// The old program's break went with its page map; the new one
		// reserves its own arena on its first brk().
		complete_vfork(mut process)

		// Same lock new_user_thread's append holds: without it, a concurrent
		// reader of process.threads (syscall_kill's broadcast path) could
		// observe this array mid-replacement.
		// Emptied, not replaced: a new empty list lost the old one's buffer.
		process.threads_lock.acquire()
		process.threads.clear()
		process.threads_lock.release()

		// The program that comes out of exec has one thread, the group leader,
		// which takes the pid as its tid. A thread other than the leader that
		// called execve gives its own number back.
		// The program keeps the scheduling policy of the thread that execs it,
		// installed before the thread is enqueued: `chrt -f 50 ./program`.
		inherited_sched := t.sched
		mut new_thread := sched.new_user_thread(process, true, entry_point, unsafe { nil },
			0, argv, envp, auxval, false) or {
			free_exec_arguments(path, argv, envp)
			abort_exec(mut process, mut t)
		}
		if t.tid != process.pid {
			proc.free_tid(t.tid)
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

		// execve keeps the signal mask and what was ignored; only handlers,
		// which pointed into the old program, go back to the default.
		new_thread.masked_signals = t.masked_signals
		for i := 0; i < t.sigactions.len; i++ {
			if u64(t.sigactions[i].sa_sigaction) == linux_sig_ign {
				new_thread.sigactions[i].sa_sigaction = voidptr(linux_sig_ign)
			}
		}
		finish_exec_signals(mut process, mut new_thread, t, false)

		// This never returns, so the caller cannot free what the exec was
		// handed; the path was lost with every exec.
		free_exec_arguments(path, argv, envp)
  release_exec_scratch()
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
