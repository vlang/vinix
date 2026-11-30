module processspawn

import os
import sync

const max_captured_stdout_bytes = 1024 * 1024

// Serialize pipe creation and spawn so concurrent launches cannot inherit
// each other's redirected descriptors.
__global g_spawn_lock = &sync.Mutex(unsafe { nil })

fn init() {
	g_spawn_lock = sync.new_mutex()
}

// run starts proc while g_spawn_lock is held, so concurrent launches cannot
// cross-wire their redirected pipes.
pub fn run(mut proc os.Process) ! {
	if g_spawn_lock == unsafe { nil } {
		return error('process launcher is not initialized')
	}
	validate_process_workdir(proc.work_folder)!
	g_spawn_lock.lock()
	defer {
		g_spawn_lock.unlock()
	}
	proc.run()
	if proc.pid <= 0 {
		return error('failed to start ${proc.filename}')
	}
}

fn validate_process_workdir(workdir string) ! {
	if workdir.len > 0 && !os.is_dir(workdir) {
		return error('working directory does not exist or is not a directory: ${workdir}')
	}
}

// execute runs one executable with an argv array and captures stdout without
// involving a shell. Callers that consume repository-controlled argument values
// must use this instead of interpolating an os.execute command string.
pub fn execute(executable string, args []string, workdir string) !os.Result {
	mut proc := os.new_process(executable)
	proc.set_args(args)
	proc.set_redirect_stdio()
	if workdir.len > 0 {
		proc.set_work_folder(workdir)
	}
	run(mut proc)!
	defer {
		proc.close()
	}
	if proc.stdio_fd[0] >= 0 {
		os.fd_close(proc.stdio_fd[0])
		proc.stdio_fd[0] = -1
	}
	stdout_fd, stderr_fd := take_output_fds(mut proc)
	stdout_result := chan string{cap: 1}
	stderr_result := chan string{cap: 1}
	// Keep the reader handles and join them: un-joined threads leak their
	// thread resources (and a mach port under Boehm GC) on every command.
	stdout_reader := spawn drain_process_fd(stdout_fd, max_captured_stdout_bytes, stdout_result)
	stderr_reader := spawn drain_process_fd(stderr_fd, 0, stderr_result)
	proc.wait()
	output := <-stdout_result
	_ = <-stderr_result
	stdout_reader.wait()
	stderr_reader.wait()
	return os.Result{
		exit_code: proc.code
		output:    output
	}
}

// ExecResult is the captured outcome of execute_captured: unlike execute, it
// keeps stderr so callers can surface the actual failure reason instead of a
// bare exit code.
pub struct ExecResult {
pub:
	exit_code int
	output    string
	stderr    string
}

// execute_captured behaves like execute but also captures stderr. Use it when
// a failure needs to be reported back to the user (for example CLI update
// errors); prefer execute for callers that only need stdout.
pub fn execute_captured(executable string, args []string, workdir string) !ExecResult {
	return execute_captured_env(executable, args, workdir, map[string]string{})
}

// An empty environment inherits the application environment.
pub fn execute_captured_env(executable string, args []string, workdir string, environment map[string]string) !ExecResult {
	return execute_captured_env_input(executable, args, workdir, environment, '')
}

// execute_captured_env_input sends data over stdin and closes it before waiting.
pub fn execute_captured_env_input(executable string, args []string, workdir string, environment map[string]string, input string) !ExecResult {
	mut proc := os.new_process(executable)
	proc.set_args(args)
	proc.set_redirect_stdio()
	if environment.len > 0 { proc.set_environment(environment) }
	if workdir.len > 0 {
		proc.set_work_folder(workdir)
	}
	run(mut proc)!
	defer {
		proc.close()
	}
	stdin_fd := proc.stdio_fd[0]
	proc.stdio_fd[0] = -1
	stdout_fd, stderr_fd := take_output_fds(mut proc)
	stdout_result := chan string{cap: 1}
	stderr_result := chan string{cap: 1}
	stdout_reader := spawn drain_process_fd(stdout_fd, max_captured_stdout_bytes, stdout_result)
	stderr_reader := spawn drain_process_fd(stderr_fd, max_captured_stdout_bytes, stderr_result)
	if stdin_fd >= 0 {
		if input.len > 0 {
			os.fd_write(stdin_fd, input)
		}
		os.fd_close(stdin_fd)
	}
	proc.wait()
	output := <-stdout_result
	stderr := <-stderr_result
	stdout_reader.wait()
	stderr_reader.wait()
	return ExecResult{
		exit_code: proc.code
		output:    output
		stderr:    stderr
	}
}

fn drain_process_fd(fd int, capture_limit int, result chan string) {
	defer {
		if fd >= 0 { os.fd_close(fd) }
	}
	mut captured := []u8{cap: 4096}
	for {
		chunk, n := os.fd_read(fd, 4096)
		if n <= 0 {
			break
		}
		if captured.len < capture_limit {
			keep := if n < capture_limit - captured.len { n } else { capture_limit - captured.len }
			if keep > 0 {
				unsafe { captured.push_many(chunk.str, keep) }
			}
		}
		unsafe { chunk.free() }
	}
	output := captured.bytestr()
	unsafe { captured.free() }
	result <- output
}

// Transfer output ownership to blocking readers, which remain valid after wait().
pub fn take_output_fds(mut proc os.Process) (int, int) {
	stdout_fd, stderr_fd := proc.stdio_fd[1], proc.stdio_fd[2]
	proc.stdio_fd[1] = -1
	proc.stdio_fd[2] = -1
	return stdout_fd, stderr_fd
}
