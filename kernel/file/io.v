// SPDX-License-Identifier: GPL-2.0-or-later
module file

import acpisync
import errno
import resource

// The caller retains the shared open description for the entire operation.
// A callback-backed resource opts in before use; its capability never changes.
// Gate allocation, acquisition and destruction never run under Handle.l.
pub fn (mut this Handle) io_gate_enter() ?bool {
	mut res := this.resource
	if !resource.sleepable_io(mut res) { return false }
	if !io_interrupts_enabled() { errno.set(errno.edeadlk); return none }
	this.l.acquire()
	mut gate := this.io_gate
	this.l.release()
	if gate == unsafe { nil } {
		candidate := acpisync.create(true)
		if candidate == unsafe { nil } { errno.set(errno.enomem); return none }
		this.l.acquire()
		if this.io_gate == unsafe { nil } { this.io_gate = candidate }
		gate = this.io_gate
		this.l.release()
		if gate != candidate && !acpisync.destroy(candidate) {
			panic('file: unpublished I/O gate retained users')
		}
	}
	if acpisync.held_by_caller(gate) { errno.set(errno.edeadlk); return none }
	if acpisync.acquire(gate, 0xffff) != 0 { errno.set(errno.ebusy); return none }
	return true
}

pub fn (mut this Handle) io_gate_leave(sleepable bool) {
	if sleepable && !acpisync.signal(this.io_gate) {
		panic('file: I/O gate released by a different owner')
	}
}

// Only the final Handle reference destroys the gate. Every waiter and running
// callback belongs to an operation that retains that same description.
fn (mut this Handle) destroy_io_gate() {
	if this.io_gate != unsafe { nil } && !acpisync.destroy(this.io_gate) {
		panic('file: final description retained I/O gate users')
	}
	this.io_gate = unsafe { nil }
}

// Gate first, metadata lock second. Position-changing operations keep the gate
// until their final metadata update, including across a sleeping callback.
pub fn (mut this Handle) io_enter() ?bool {
	sleepable := this.io_gate_enter()?
	this.l.acquire()
	return sleepable
}

pub fn (mut this Handle) io_leave(sleepable bool) {
	this.l.release()
	this.io_gate_leave(sleepable)
}

// Legacy backends retain the original lock-on-entry contract (inotify and
// signalfd explicitly drop/reacquire l). Only opted-in callbacks release l;
// the separate gate still excludes another read, write or seek on this Handle.
pub fn (mut this Handle) io_read(sleepable bool, buf voidptr, loc u64, count u64) ?i64 {
	if !sleepable { return this.resource.read(voidptr(this), buf, loc, count) }
	this.l.release()
	defer { this.l.acquire() }
	return this.resource.read(voidptr(this), buf, loc, count)
}

pub fn (mut this Handle) io_write(sleepable bool, buf voidptr, loc u64, count u64) ?i64 {
	if !sleepable { return this.resource.write(voidptr(this), buf, loc, count) }
	this.l.release()
	defer { this.l.acquire() }
	return this.resource.write(voidptr(this), buf, loc, count)
}

fn (mut this Handle) io_append(sleepable bool, buf voidptr, count u64, limit u64) ?resource.AppendResult {
	mut res := this.resource
	if !sleepable { return resource.append_write(mut res, voidptr(this), buf, count, limit) }
	this.l.release()
	defer { this.l.acquire() }
	return resource.append_write(mut res, voidptr(this), buf, count, limit)
}

fn (mut this Handle) io_sync(sleepable bool) ? {
	mut res := this.resource
	if !sleepable { return resource.sync_resource(mut res, voidptr(this)) }
	this.l.release()
	defer { this.l.acquire() }
	return resource.sync_resource(mut res, voidptr(this))
}
