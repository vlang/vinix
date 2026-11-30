@[has_globals]
module proc

pub struct Thread {
pub mut:
	must_exit bool
	masked_signals u64
	pending u64
	process &Process = unsafe { nil }
}

pub struct Process {
pub mut:
	job_stop_signal int
	pid int
	accounting_id u64
	gpu_time_ns u64
}

__global host_task Thread
__global host_process &Process = unsafe { nil }

pub fn set_live_process(process &Process) {
	host_process = unsafe { process }
}

pub fn lock_table() {}
pub fn unlock_table() {}

pub fn process_at(pid int) &Process {
	return if host_process != unsafe { nil } && host_process.pid == pid { host_process } else { unsafe { nil } }
}

pub fn current_thread() &Thread { return &host_task }

pub fn pending_signals(t &Thread) u64 { return t.pending }

pub fn interrupted() bool { return host_task.must_exit || host_task.pending & ~host_task.masked_signals != 0 }
