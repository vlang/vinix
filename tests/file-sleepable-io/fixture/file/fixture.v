// SPDX-License-Identifier: GPL-2.0-or-later
@[has_globals]
module file

import acpisync
import errno
import irqstate
import klock
import resource

// The production helper is compiled unchanged against the fields it owns.
pub struct Handle {
pub mut:
	resource &resource.Resource
	l        klock.Lock
	io_gate  voidptr
	loc      i64
}

fn io_interrupts_enabled() bool { return irqstate.enabled() }

struct Probe {
mut:
	selected bool
	fail     bool
	calls    int
	block    bool
	entered  chan bool
	resume   chan bool
}

fn (mut probe Probe) callback(handle voidptr, count u64) ?i64 {
	mut description := unsafe { &Handle(handle) }
	if probe.selected {
		assert irqstate.enabled()
		assert !description.l.held()
		assert acpisync.held_by_caller(description.io_gate)
	} else {
		assert !irqstate.enabled()
		assert description.l.held()
		assert description.io_gate == unsafe { nil }
	}
	probe.calls++
	if probe.block {
		probe.entered <- true
		_ := <-probe.resume
	}
	if probe.fail {
		errno.set(errno.eio)
		return none
	}
	return i64(count)
}

struct Selected {
mut:
	probe &Probe
}

fn (backend &Selected) sleepable_io() bool { return backend.probe.selected }

fn (mut backend Selected) read(handle voidptr, _buf voidptr, _loc u64, count u64) ?i64 {
	return backend.probe.callback(handle, count)
}

fn (mut backend Selected) write(handle voidptr, _buf voidptr, _loc u64, count u64) ?i64 {
	return backend.probe.callback(handle, count)
}

struct Legacy {
mut:
	probe &Probe
}

fn (mut backend Legacy) read(handle voidptr, _buf voidptr, _loc u64, count u64) ?i64 {
	return backend.probe.callback(handle, count)
}

fn (mut backend Legacy) write(handle voidptr, _buf voidptr, _loc u64, count u64) ?i64 {
	return backend.probe.callback(handle, count)
}

fn cleanup(mut description Handle) {
	assert irqstate.enabled()
	assert !description.l.held()
	description.destroy_io_gate()
	assert description.io_gate == unsafe { nil }
	description.l.destroy()
	assert acpisync.snapshot().live == 0
}

fn rejected_enter(mut description Handle, code u64) {
	if _ := description.io_enter() {
		assert false, 'unexpected I/O gate admission'
	} else {
		assert errno.get() == code
	}
}

__global publication_target = unsafe { &Handle(nil) }
__global publication_winner voidptr

fn publish_competing_candidate() {
	// Re-enter between allocation and publication, exactly where a second
	// CPU may publish the gate first. The hook is consumed before re-entry.
	mode := publication_target.io_enter() or { panic('competing publication failed') }
	assert mode
	publication_winner = publication_target.io_gate
	publication_target.io_leave(mode)
}

fn writer(handle &Handle, finished chan bool) {
	mut description := unsafe { handle }
	mode := description.io_enter() or { panic('writer admission') }
	written := description.io_write(mode, unsafe { nil }, u64(description.loc), 4) or {
		panic('writer callback')
	}
	description.loc += written
	description.io_leave(mode)
	finished <- true
}

fn position_contender(handle &Handle, observed chan i64) {
	mut description := unsafe { handle }
	mode := description.io_enter() or { panic('position admission') }
	position := description.loc
	description.loc += 10
	description.io_leave(mode)
	observed <- position
}
