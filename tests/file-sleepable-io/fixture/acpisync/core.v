// SPDX-License-Identifier: GPL-2.0-or-later
@[has_globals]
module acpisync

import irqstate
import errno
import sync

struct Gate {
mut:
	mutex        sync.Mutex
	meta         sync.Mutex
	owner        u64
	waiters      int
	watch        bool
	wait_started chan bool
}

pub struct Counts {
pub mut:
	created   int
	destroyed int
	live      int
	acquired  int
	released  int
}

__global (
	counts_guard    = unsafe { &sync.Mutex(nil) }
	counts          Counts
	create_failure  bool
	acquire_failure bool
	creation_hook   fn () = unsafe { nil }
)

pub fn reset() {
	irqstate.initialize()
	errno.initialize()
	assert irqstate.enabled()
	if counts_guard == unsafe { nil } { counts_guard = sync.new_mutex() }
	counts_guard.lock()
	assert counts.live == 0
	counts = Counts{}
	create_failure = false
	acquire_failure = false
	creation_hook = unsafe { nil }
	counts_guard.unlock()
}

pub fn snapshot() Counts {
	counts_guard.lock()
	result := counts
	counts_guard.unlock()
	return result
}

pub fn fail_create() {
	counts_guard.lock()
	create_failure = true
	counts_guard.unlock()
}

pub fn fail_acquire() {
	counts_guard.lock()
	acquire_failure = true
	counts_guard.unlock()
}

pub fn during_create(hook fn ()) { creation_hook = hook }

pub fn create(mutex bool) voidptr {
	assert irqstate.enabled() && mutex
	counts_guard.lock()
	fail := create_failure
	create_failure = false
	counts_guard.unlock()
	if fail { return unsafe { nil } }
	mut gate := &Gate{}
	gate.mutex.init()
	gate.meta.init()
	counts_guard.lock()
	counts.created++
	counts.live++
	hook := creation_hook
	creation_hook = unsafe { nil }
	counts_guard.unlock()
	if hook != unsafe { nil } { hook() }
	return voidptr(gate)
}

pub fn destroy(handle voidptr) bool {
	assert irqstate.enabled()
	if handle == unsafe { nil } { return true }
	mut gate := unsafe { &Gate(handle) }
	gate.meta.lock()
	quiet := gate.owner == 0 && gate.waiters == 0
	gate.meta.unlock()
	if !quiet { return false }
	gate.meta.destroy()
	gate.mutex.destroy()
	unsafe { free(gate) }
	counts_guard.lock()
	counts.destroyed++
	counts.live--
	counts_guard.unlock()
	return true
}

pub fn held_by_caller(handle voidptr) bool {
	assert irqstate.enabled()
	mut gate := unsafe { &Gate(handle) }
	gate.meta.lock()
	owned := gate.owner == sync.thread_id()
	gate.meta.unlock()
	return owned
}

pub fn acquire(handle voidptr, timeout u16) int {
	assert irqstate.enabled() && timeout == 0xffff
	counts_guard.lock()
	fail := acquire_failure
	acquire_failure = false
	counts_guard.unlock()
	if fail { return 18 }
	mut gate := unsafe { &Gate(handle) }
	gate.meta.lock()
	gate.waiters++
	notify := gate.owner != 0 && gate.watch
	notification := gate.wait_started
	gate.meta.unlock()
	if notify { notification <- true }
	gate.mutex.lock()
	gate.meta.lock()
	gate.waiters--
	assert gate.owner == 0
	gate.owner = sync.thread_id()
	gate.meta.unlock()
	counts_guard.lock()
	counts.acquired++
	counts_guard.unlock()
	return 0
}

pub fn signal(handle voidptr) bool {
	assert irqstate.enabled()
	mut gate := unsafe { &Gate(handle) }
	gate.meta.lock()
	if gate.owner != sync.thread_id() {
		gate.meta.unlock()
		return false
	}
	gate.owner = 0
	gate.meta.unlock()
	gate.mutex.unlock()
	counts_guard.lock()
	counts.released++
	counts_guard.unlock()
	return true
}

pub fn observe_waiter(handle voidptr, notification chan bool) {
	mut gate := unsafe { &Gate(handle) }
	gate.meta.lock()
	gate.wait_started = notification
	gate.watch = true
	gate.meta.unlock()
}
