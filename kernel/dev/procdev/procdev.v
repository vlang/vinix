// SPDX-License-Identifier: GPL-2.0-or-later
// Copyright (c) 2026 Alexander Medvednikov
// /dev/processes — one read, one picture of every process on the machine.
//
// A monitor that opens a file per process can race exits. This node provides a single
// snapshot taken under the process table's own lock: a short header, then one
// fixed-size record per process. Everything in it is a running total or an
// absolute quantity, never a rate — a reader that wants "percent of a CPU"
// takes two snapshots and divides the difference in `cpu_time_ns` by the
// difference in `sample_ns`, which is the only way to get a figure that means
// anything over an interval the kernel was never told about.
//
// The node is read-only and a read never blocks.
@[has_globals]
module procdev

import resource
import fs
import stat
import klock
import katomic
import errno
import file
import memory
import proc
import time
import event.eventstruct

// A process' name here is the path it was executed from with its pid appended,
// so the part worth reading is at the end. The field is sized to hold a whole
// path from this image rather than to be tidy: truncating one would cut off
// exactly the basename a reader is looking for. A longer name is still
// truncated rather than refused.
pub const name_len = 64

// The original device retains its fixed layout for existing readers. The
// versioned device adds counters without requiring a second process walk.
pub const table_version = u32(1)
const extended_table_version = u32(2)
const exit_table_version = u32(1)

// A cap on how much of one snapshot a single read can produce, so a reader
// asking for a gigabyte does not get one. Vinix's pid space is far larger than
// the number of processes it will ever run at once.
pub const max_records = 512

// ProcessSample is one process. `memory_bytes` is its resident set size,
// including shared pages as in /proc/<pid>/stat.
pub struct ProcessSample {
pub mut:
	pid     i32
	ppid    i32
	threads i32
	// Explicit, so that the two u64s below land on an eight byte boundary
	// under any compiler rather than by the good luck of the fields above.
	reserved     i32
	memory_bytes u64
	cpu_time_ns  u64
	name         [name_len]u8
}

struct ProcessSampleV2 {
mut:
	base ProcessSample
	accounting_id u64
	gpu_time_ns u64
}

// ProcessTable heads every read. `count` is how many records follow and
// `total` how many processes existed when the snapshot was taken; `total`
// being the larger of the two is how a reader learns its buffer was too small
// rather than that processes disappeared.
pub struct ProcessTable {
pub mut:
	version      u32
	record_size  u32
	count        u32
	total        u32
	sample_ns    u64
	total_memory u64
	free_memory  u64
}

struct ProcessExitTable {
	version     u32
	record_size u32
	count       u32
	reserved    u32
}

enum ProcessView {
	live
	extended
	exits
	crashes
}

struct Processes {
pub mut:
	stat     stat.Stat
	refcount int
	l        klock.Lock
	event    eventstruct.Event
	status   int
	can_mmap bool
	view     ProcessView
}

__global (
	processes_res = &Processes(unsafe { nil })
	processes_v2_res = &Processes(unsafe { nil })
	process_exits_res = &Processes(unsafe { nil })
	process_crashes_res = &Processes(unsafe { nil })
)

fn (mut this Processes) mmap(_handle voidptr, _page u64, _flags int) voidptr {
	return unsafe { nil }
}

// copy_name writes a process' name into a record, truncated to fit and always
// left NUL-terminated so a reader can treat it as a C string.
fn copy_name(mut sample ProcessSample, name string) {
	mut length := name.len
	if length > name_len - 1 {
		length = name_len - 1
	}
	for i := 0; i < length; i++ {
		sample.name[i] = unsafe { name.str[i] }
	}
	for i := length; i < name_len; i++ {
		sample.name[i] = 0
	}
}

fn (mut this Processes) read(_handle voidptr, buf voidptr, _loc u64, count u64) ?i64 {
	if this.view == .exits || this.view == .crashes {
		return read_process_exits(buf, count, this.view == .crashes)
	}
	if count < u64(sizeof(ProcessTable)) {
		errno.set(errno.einval)
		return none
	}

	// How many records the caller's buffer has room for after the header.
	has_extended_records := this.view == .extended
	record_size := if has_extended_records { sizeof(ProcessSampleV2) } else { sizeof(ProcessSample) }
	mut capacity := (count - u64(sizeof(ProcessTable))) / u64(record_size)
	if capacity > max_records {
		capacity = max_records
	}

	mut header := ProcessTable{
		version: if has_extended_records { extended_table_version } else { table_version }
		record_size: u32(record_size)
		total_memory: memory.total_bytes()
		free_memory: memory.free_bytes()
	}

	records := unsafe { &u8(buf) + sizeof(ProcessTable) }

	// The whole walk happens with the table locked: a `&Process` taken out of
	// it is only valid while the lock is held, and copying the pointers out to
	// read them afterwards would be reading memory an exit had already freed.
	proc.lock_table()
	header.sample_ns = time.monotonic_ns()
	gpu_available := has_extended_records && proc.has_gpu_accounting()
	for pid := 1; pid < proc.max_pid; pid++ {
		process := proc.process_at(pid)
		if unsafe { process == nil } {
			continue
		}
		header.total++
		if u64(header.count) >= capacity {
			continue
		}
		address := unsafe { records + u64(header.count) * record_size }
		mut sample := unsafe { &ProcessSample(address) }
		sample.pid = i32(process.pid)
		sample.ppid = i32(process.ppid)
		sample.threads = i32(process.threads.len)
		sample.reserved = 0
	sample.memory_bytes = process.pagemap.resident_size()
		sample.cpu_time_ns = process.cpu_time_ns
		copy_name(mut sample, process.name)
		if has_extended_records {
			mut extended := unsafe { &ProcessSampleV2(address) }
			extended.accounting_id = process.accounting_id
			extended.gpu_time_ns = if gpu_available { process.gpu_time_ns } else { max_u64 }
		}
		header.count++
	}
	proc.unlock_table()

	unsafe {
		C.memcpy(buf, &header, sizeof(ProcessTable))
	}

	return i64(u64(sizeof(ProcessTable)) + u64(header.count) * record_size)
}

fn read_process_exits(buf voidptr, count u64, crashes bool) ?i64 {
	header_size := u64(sizeof(ProcessExitTable))
	record_size := u64(if crashes { sizeof(proc.ActivityCrash) } else { sizeof(proc.ActivityExit) })
	if count < header_size {
		errno.set(errno.einval)
		return none
	}
	available := (count - header_size) / record_size
	capacity := if available > proc.activity_exit_capacity { proc.activity_exit_capacity } else { int(available) }
	records := unsafe { &u8(buf) + header_size }
	written := proc.copy_activity_exits(records, capacity, crashes)
	header := ProcessExitTable{
		version: exit_table_version
		record_size: u32(record_size)
		count: u32(written)
	}
	unsafe { C.memcpy(buf, &header, header_size) }
	return i64(header_size + u64(written) * record_size)
}

fn (mut this Processes) write(_handle voidptr, _buf voidptr, _loc u64, _count u64) ?i64 {
	errno.set(errno.eperm)
	return none
}

fn (mut this Processes) ioctl(handle voidptr, request u64, argp voidptr) ?int {
	return resource.default_ioctl(handle, request, argp)
}

fn (mut this Processes) unref(_handle voidptr) ? {
	katomic.dec(mut &this.refcount)
}

fn (mut this Processes) link(_handle voidptr) ? {
	katomic.inc(mut &this.stat.nlink)
}

fn (mut this Processes) unlink(_handle voidptr) ? {
	katomic.dec(mut &this.stat.nlink)
}

fn (mut this Processes) grow(_handle voidptr, _new_size u64) ? {
	return none
}

// initialise publishes /dev/processes. A snapshot is built on demand, so there
// is no sampling thread behind this and nothing to start.
pub fn initialise() {
	processes_res = register_process_table('processes', .live, sizeof(ProcessSample))
	processes_v2_res = register_process_table('processes-v2', .extended, sizeof(ProcessSampleV2))
	process_exits_res = register_process_table('process-exits', .exits, sizeof(proc.ActivityExit))
	process_crashes_res = register_process_table('process-crashes', .crashes, sizeof(proc.ActivityCrash))
}

fn register_process_table(name string, view ProcessView, record_size u64) &Processes {
	mut res := &Processes{view: view}

	// A whole table's worth, which is what a reader should size its buffer at
	// to be sure of getting every process in one read.
	res.stat.size = if view == .exits || view == .crashes {
		u64(sizeof(ProcessExitTable)) + u64(proc.activity_exit_capacity) * record_size
	} else {
		u64(sizeof(ProcessTable)) + u64(max_records) * record_size
	}
	res.stat.blocks = 0
	res.stat.blksize = record_size
	res.stat.rdev = resource.create_dev_id()
	// Read-only to everyone: this says who is running what, and nothing here
	// is writable in the first place.
	res.stat.mode = 0o444 | stat.ifchr

	// A read never blocks, so the node is always ready.
	res.status |= file.pollin

	fs.devtmpfs_add_device(res, name)
	return res
}
