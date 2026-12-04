// SPDX-License-Identifier: GPL-2.0-or-later
module file

import acpisync
import errno
import irqstate
import resource
import time

fn await_notice(notification chan bool, stage string) {
	select {
		accepted := <-notification {
			assert accepted
		}
		5 * time.second {
			panic('file I/O fixture timed out: ' + stage)
		}
	}
}

fn test_selected_callbacks_restore_metadata_and_keep_one_gate() {
	acpisync.reset()
	mut probe := Probe{ selected: true }
	mut description := Handle{ resource: &resource.Resource(Selected{ probe: unsafe { &probe } }) }
	description.l.init()
	for _ in 0 .. 20 {
		mode := description.io_enter() or { panic('I/O admission') }
		assert mode && !irqstate.enabled() && description.l.held()
		assert description.io_read(mode, unsafe { nil }, 0, 3) or { panic('read') } == 3
		assert !irqstate.enabled() && description.l.held()
		assert description.io_write(mode, unsafe { nil }, 0, 5) or { panic('write') } == 5
		appended := description.io_append(mode, unsafe { nil }, 7, 100) or { panic('append') }
		assert appended.written == 7 && appended.end == 7
		description.io_sync(mode) or { panic('sync') }
		description.io_leave(mode)
		assert irqstate.enabled() && !description.l.held()
	}
	assert probe.calls == 80
	assert acpisync.snapshot().created == 1
	assert acpisync.snapshot().acquired == 20
	assert acpisync.snapshot().released == 20
	cleanup(mut description)
	assert acpisync.snapshot().destroyed == 1
}

fn test_legacy_and_declined_capability_keep_original_lock_contract() {
	acpisync.reset()
	mut probe := Probe{}
	mut legacy := Handle{ resource: &resource.Resource(Legacy{ probe: unsafe { &probe } }) }
	legacy.l.init()
	mode := legacy.io_enter() or { panic('legacy admission') }
	assert !mode
	assert legacy.io_read(mode, unsafe { nil }, 0, 1) or { panic('legacy read') } == 1
	assert legacy.io_write(mode, unsafe { nil }, 0, 1) or { panic('legacy write') } == 1
	legacy.io_leave(mode)
	cleanup(mut legacy)
	mut declined := Handle{ resource: &resource.Resource(Selected{ probe: unsafe { &probe } }) }
	declined.l.init()
	declined_mode := declined.io_enter() or { panic('declined admission') }
	assert !declined_mode
	assert declined.io_write(declined_mode, unsafe { nil }, 0, 1) or { panic('declined write') } == 1
	declined.io_leave(declined_mode)
	cleanup(mut declined)
	assert acpisync.snapshot().created == 0 && probe.calls == 3
}

fn test_atomic_entry_and_allocation_failure_publish_nothing() {
	acpisync.reset()
	mut probe := Probe{ selected: true }
	mut description := Handle{ resource: &resource.Resource(Selected{ probe: unsafe { &probe } }) }
	description.l.init()
	irqstate.set_enabled(false)
	rejected_enter(mut description, errno.edeadlk)
	assert !irqstate.enabled() && description.io_gate == unsafe { nil }
	irqstate.set_enabled(true)
	acpisync.fail_create()
	rejected_enter(mut description, errno.enomem)
	assert irqstate.enabled() && !description.l.held()
	assert description.io_gate == unsafe { nil }
	assert acpisync.snapshot().created == 0 && probe.calls == 0
	cleanup(mut description)
}

fn test_failed_acquisition_keeps_reusable_gate_without_lock_ownership() {
	acpisync.reset()
	mut probe := Probe{ selected: true }
	mut description := Handle{ resource: &resource.Resource(Selected{ probe: unsafe { &probe } }) }
	description.l.init()
	acpisync.fail_acquire()
	rejected_enter(mut description, errno.ebusy)
	assert irqstate.enabled() && !description.l.held()
	assert description.io_gate != unsafe { nil }
	assert !acpisync.held_by_caller(description.io_gate)
	assert probe.calls == 0
	mode := description.io_enter() or { panic('retry admission') }
	assert mode
	description.io_leave(mode)
	assert acpisync.snapshot().created == 1 && acpisync.snapshot().acquired == 1
	cleanup(mut description)
}

fn test_callback_errors_reacquire_metadata_before_returning() {
	acpisync.reset()
	mut probe := Probe{ selected: true, fail: true }
	mut description := Handle{ resource: &resource.Resource(Selected{ probe: unsafe { &probe } }) }
	description.l.init()
	mode := description.io_enter() or { panic('error admission') }
	if _ := description.io_read(mode, unsafe { nil }, 0, 1) {
		assert false
	}
	assert errno.get() == errno.eio && description.l.held() && !irqstate.enabled()
	if _ := description.io_write(mode, unsafe { nil }, 0, 1) {
		assert false
	}
	assert errno.get() == errno.eio && description.l.held() && !irqstate.enabled()
	if _ := description.io_append(mode, unsafe { nil }, 1, 100) {
		assert false
	}
	assert errno.get() == errno.eio && description.l.held() && !irqstate.enabled()
	mut sync_failed := false
	description.io_sync(mode) or {
		assert errno.get() == errno.eio
		sync_failed = true
	}
	assert sync_failed
	assert description.l.held() && !irqstate.enabled()
	description.io_leave(mode)
	assert irqstate.enabled() && probe.calls == 4
	cleanup(mut description)
}

fn test_recursive_gate_entry_refuses_without_releasing_original_owner() {
	acpisync.reset()
	mut probe := Probe{ selected: true }
	mut description := Handle{ resource: &resource.Resource(Selected{ probe: unsafe { &probe } }) }
	description.l.init()
	mode := description.io_gate_enter() or { panic('outer admission') }
	assert mode && irqstate.enabled()
	rejected_enter(mut description, errno.edeadlk)
	assert acpisync.held_by_caller(description.io_gate)
	assert !description.l.held()
	description.io_gate_leave(mode)
	assert acpisync.snapshot().acquired == 1 && acpisync.snapshot().released == 1
	cleanup(mut description)
}

fn test_losing_lazy_publication_candidate_is_destroyed_once() {
	acpisync.reset()
	mut probe := Probe{ selected: true }
	mut description := Handle{ resource: &resource.Resource(Selected{ probe: unsafe { &probe } }) }
	description.l.init()
	publication_target = unsafe { &description }
	publication_winner = unsafe { nil }
	acpisync.during_create(publish_competing_candidate)
	mode := description.io_enter() or { panic('publication admission') }
	assert mode && description.io_gate == publication_winner
	description.io_leave(mode)
	assert acpisync.snapshot().created == 2
	assert acpisync.snapshot().destroyed == 1 && acpisync.snapshot().live == 1
	assert acpisync.snapshot().acquired == 2 && acpisync.snapshot().released == 2
	publication_target = unsafe { nil }
	cleanup(mut description)
	assert acpisync.snapshot().destroyed == 2
}

fn test_shared_description_position_waits_until_callback_and_update_finish() {
	acpisync.reset()
	entered := chan bool{cap: 1}
	resume := chan bool{cap: 1}
	wait_started := chan bool{cap: 1}
	writer_finished := chan bool{cap: 1}
	observed := chan i64{cap: 1}
	mut probe := Probe{ selected: true, block: true, entered: entered, resume: resume }
	mut description := Handle{ resource: &resource.Resource(Selected{ probe: unsafe { &probe } }) }
	description.l.init()
	// Publish before spawning so this case isolates active-operation exclusion.
	mode := description.io_gate_enter() or { panic('setup admission') }
	description.io_gate_leave(mode)
	acpisync.observe_waiter(description.io_gate, wait_started)
	writer_thread := spawn writer(unsafe { &description }, writer_finished)
	await_notice(entered, 'callback entry')
	// Metadata remains available while the callback sleeps, but the second
	// operation cannot enter the position critical section on this same Handle.
	description.l.acquire()
	assert description.loc == 0
	description.l.release()
	position_thread := spawn position_contender(unsafe { &description }, observed)
	await_notice(wait_started, 'second gate acquisition')
	mut prematurely_finished := false
	select {
		_ := <-observed {
			prematurely_finished = true
		}
		else {
		}
	}
	assert !prematurely_finished
	resume <- true
	await_notice(writer_finished, 'callback and position completion')
	mut position := i64(-1)
	select {
		value := <-observed {
			position = value
		}
		5 * time.second {
			panic('file I/O fixture timed out: waiting position operation')
		}
	}
	writer_thread.wait()
	position_thread.wait()
	assert position == 4
	assert description.loc == 14 && irqstate.enabled()
	cleanup(mut description)
}
