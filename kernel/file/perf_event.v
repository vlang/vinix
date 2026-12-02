// SPDX-License-Identifier: GPL-2.0-or-later
module file

import errno
import event.eventstruct
import katomic
import kbudget
import klock
import memory
import proc
import resource
import stat
import usercopy

const perf_type_software = u32(1)
const perf_count_sw_task_clock = u64(1)
const perf_attr_version_zero = u32(64)
const perf_attr_supported_size = u32(128)
const perf_attr_disabled = u8(1)
const perf_format_time_enabled = u64(1 << 0)
const perf_format_time_running = u64(1 << 1)
const perf_format_id = u64(1 << 2)
const perf_format_lost = u64(1 << 4)
const perf_task_clock_formats = perf_format_time_enabled | perf_format_time_running | perf_format_id | perf_format_lost

const perf_flag_fd_cloexec = u64(1 << 3)
const perf_open_flags = u64(0xf)
const perf_event_ioc_enable = u64(0x2400)
const perf_event_ioc_disable = u64(0x2401)
const perf_event_ioc_reset = u64(0x2403)
const perf_event_ioc_id = u64(0x80082407)

__global next_perf_event_id u64

struct PerfTaskClockAttr {
	disabled    bool
	read_format u64
}

struct PerfTaskClockEvent {
	id          u64
	read_format u64
mut:
	stat     stat.Stat
	refcount int
	l        klock.Lock
	event    eventstruct.Event
	status   int
	can_mmap bool

	clock       &proc.TaskPerfClock = unsafe { nil }
	charge      kbudget.Charge
	box         &resource.Resource = unsafe { nil }
	enabled     bool
	started_ns  u64
	running_ns  u64
	reset_ns    u64
}

fn (this &PerfTaskClockEvent) running_locked(now u64) u64 {
	return this.running_ns + if this.enabled && now >= this.started_ns {
		now - this.started_ns
	} else {
		u64(0)
	}
}

fn (mut this PerfTaskClockEvent) read(_handle voidptr, buf voidptr, _loc u64, count u64) ?i64 {
	values := unsafe { &u64(C.vinix_stack_alloc(5 * sizeof(u64))) }
	this.l.acquire()
	running_ns := this.running_locked(this.clock.elapsed_ns())
	value := running_ns - this.reset_ns
	this.l.release()
	mut words := 1
	unsafe {
		values[0] = value
		// This per-thread software event always runs while enabled on its task.
		for flag in [perf_format_time_enabled, perf_format_time_running]! {
			if this.read_format & flag != 0 {
				values[words] = running_ns
				words++
			}
		}
		if this.read_format & perf_format_id != 0 {
			values[words] = this.id
			words++
		}
		if this.read_format & perf_format_lost != 0 {
			values[words] = 0
			words++
		}
	}
	size := u64(words) * sizeof(u64)
	if count < size { errno.set(errno.enospc); return none }
	if buf == unsafe { nil } { errno.set(errno.efault); return none }
	unsafe { C.memcpy(buf, values, size) }
	return i64(size)
}

fn (mut this PerfTaskClockEvent) ioctl(handle voidptr, request u64, argument voidptr) ?int {
	if request == perf_event_ioc_id {
		if !usercopy.copy_to_user(u64(argument), unsafe { &this.id }, sizeof(u64)) {
			errno.set(errno.efault)
			return none
		}
		return 0
	}
	this.l.acquire()
	defer { this.l.release() }
	match request {
		perf_event_ioc_enable {
			if !this.enabled {
				this.started_ns = this.clock.elapsed_ns()
				this.enabled = true
			}
		}
		perf_event_ioc_disable {
			if this.enabled {
				this.running_ns = this.running_locked(this.clock.elapsed_ns())
				this.enabled = false
			}
		}
		perf_event_ioc_reset {
			this.reset_ns = this.running_locked(this.clock.elapsed_ns())
		}
		else { return resource.default_ioctl(handle, request, argument) }
	}
	return 0
}

fn (mut this PerfTaskClockEvent) unref(_handle voidptr) ? {
	if katomic.dec(mut &this.refcount) { return }
	this.clock.release()
	kbudget.release(this.charge)
	unsafe {
		free(voidptr(this.box))
		free(voidptr(this))
	}
}

fn (mut this PerfTaskClockEvent) write(_handle voidptr, _buf voidptr, _loc u64, _count u64) ?i64 {
	errno.set(errno.ebadf)
	return none
}

fn (mut this PerfTaskClockEvent) mmap(_handle voidptr, _page u64, _flags int) voidptr {
	return unsafe { nil }
}

fn (mut this PerfTaskClockEvent) grow(_handle voidptr, _size u64) ? { errno.set(errno.einval); return none }
fn (mut this PerfTaskClockEvent) link(_handle voidptr) ? { errno.set(errno.eperm); return none }
fn (mut this PerfTaskClockEvent) unlink(_handle voidptr) ? { errno.set(errno.eperm); return none }

fn perf_attr_size_error(address u64) {
	size := perf_attr_supported_size
	if !usercopy.copy_to_user(address + 4, unsafe { voidptr(&size) }, sizeof(u32)) {
		errno.set(errno.efault)
		return
	}
	errno.set(errno.e2big)
}

// Copy a bounded versioned UAPI prefix. A declared extension must be zero
// unless it is supported, including bytes after the last known ABI field.
fn perf_task_clock_attr(address u64) ?PerfTaskClockAttr {
	mut header := unsafe { &u32(C.vinix_stack_alloc(2 * sizeof(u32))) }
	if !usercopy.copy_from_user(header, address, 2 * sizeof(u32)) {
		errno.set(errno.efault)
		return none
	}
	declared := unsafe { header[1] }
	size := if declared == 0 { perf_attr_version_zero } else { declared }
	if size < perf_attr_version_zero || u64(size) > memory.page_size {
		perf_attr_size_error(address)
		return none
	}
	if !usercopy.user_range(address, u64(size)) { errno.set(errno.efault); return none }
	attr := unsafe { &u8(C.vinix_stack_alloc(u64(perf_attr_supported_size))) }
	known := if size < perf_attr_supported_size { size } else { perf_attr_supported_size }
	if !usercopy.copy_from_user(attr, address, u64(known)) { errno.set(errno.efault); return none }
	if size > known {
		// Scan the tail in bounded chunks without allocating user-sized scratch.
		tail := unsafe { &u8(C.vinix_stack_alloc(64)) }
		mut offset := known
		for offset < size {
			count := if size - offset < 64 { size - offset } else { u32(64) }
			if !usercopy.copy_from_user(tail, address + u64(offset), u64(count)) {
				errno.set(errno.efault)
				return none
			}
			for i in 0 .. count {
				if unsafe { tail[i] } != 0 {
					perf_attr_size_error(address)
					return none
				}
			}
			offset += count
		}
	}
	if unsafe { *&u32(attr) != perf_type_software || *&u64(attr + 8) != perf_count_sw_task_clock } {
		errno.set(errno.enoent)
		return none
	}
	read_format := unsafe { *&u64(attr + 32) }
	if read_format & ~perf_task_clock_formats != 0 { errno.set(errno.eopnotsupp); return none }
	for i in 16 .. known {
		if i >= 32 && i < 40 { continue }
		byte := unsafe { attr[i] }
		allowed := if i == 40 { perf_attr_disabled } else { u8(0) }
		if byte & ~allowed != 0 { errno.set(errno.eopnotsupp); return none }
	}
	return PerfTaskClockAttr{disabled: unsafe { attr[40] & perf_attr_disabled != 0 }, read_format: read_format}
}

pub fn syscall_perf_event_open(_ voidptr, attr u64, pid i32, cpu i32, group i32, flags u64) (u64, u64) {
	if flags & ~perf_open_flags != 0 { return errno.err, errno.einval }
	settings := perf_task_clock_attr(attr) or { return errno.err, errno.get() }
	if cpu < -1 || (pid == -1 && cpu == -1) { return errno.err, errno.einval }
	if pid < -1 { return errno.err, errno.esrch }
	if cpu != -1 || group != -1 || flags & ~perf_flag_fd_cloexec != 0 {
		return errno.err, errno.eopnotsupp
	}
	if pid != 0 && int(pid) != proc.own_tid(proc.current_thread()) { return errno.err, errno.eacces }
	charge := proc.reserve_kernel(.file, 768) or { return errno.err, errno.get() }
	clock := proc.retain_current_task_perf_clock() or {
		kbudget.release(charge)
		return errno.err, errno.get()
	}
	mut counter := &PerfTaskClockEvent{
		id: katomic.inc(mut &next_perf_event_id) + 1
		read_format: settings.read_format
		clock: clock
		charge: charge
		enabled: !settings.disabled
		started_ns: if settings.disabled { u64(0) } else { clock.elapsed_ns() }
	} @[freed]
	counter.stat.mode = stat.ifchr | 0o600
	counter.stat.blksize = 8
	counter.box = &resource.Resource(unsafe { counter }) @[freed]
	open_flags := if flags & perf_flag_fd_cloexec != 0 { resource.o_cloexec } else { resource.o_rdonly }
	mut res := counter.box
	fd := fdnum_create_from_resource(unsafe { nil }, mut res, open_flags, 0, false) or { return errno.err, errno.get() }
	return u64(fd), 0
}
