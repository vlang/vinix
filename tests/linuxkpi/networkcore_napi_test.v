// SPDX-License-Identifier: GPL-2.0-only
module networkcore

fn test_napi_initial_disabled_state_and_enable() {
	mut f := napi_fixture()
	defer { free_napi_fixture(f) }
	assert f.original_state == (napi_listed | napi_sched | napi_npsvc)
	assert !f.scheduler.disable_begin(f.handle)
	assert !f.scheduler.enqueue(f.handle)
	assert !f.scheduler.prepare(f.handle)
	assert f.original_state == (napi_listed | napi_sched | napi_npsvc | napi_missed)
	assert f.scheduler.enable(f.handle)
	assert f.original_state == (napi_listed | napi_missed)
	assert !f.scheduler.enable(f.handle)
	assert f.scheduler.schedule(f.handle)
	assert f.scheduler.dispatch_one().kind == .polled
	assert !f.first_complete
	assert f.scheduler.has_work()
	assert f.scheduler.dispatch_one().kind == .polled
	assert f.last_complete
	assert !f.scheduler.has_work()
	f.retire_enabled()
}

fn test_napi_duplicate_schedule_repolls_without_reenabling_irq() {
	mut f := napi_fixture()
	defer { free_napi_fixture(f) }
	assert f.scheduler.enable(f.handle)
	assert f.scheduler.schedule(f.handle)
	assert !f.scheduler.schedule(f.handle)
	assert f.original_state == (napi_listed | napi_sched | napi_missed)
	assert f.scheduler.dispatch_one().kind == .polled
	assert !f.first_complete
	assert f.original_state == (napi_listed | napi_sched)
	assert f.scheduler.dispatch_one().kind == .polled
	assert f.last_complete
	assert f.original_state == napi_listed
	assert f.scheduler.quiescent(f.handle)
	assert f.polls == 2
	f.retire_enabled()
}

fn test_napi_full_budget_retains_owner_and_repolls() {
	mut f := napi_fixture()
	defer { free_napi_fixture(f) }
	f.mode = .full_once
	assert f.scheduler.enable(f.handle)
	assert f.scheduler.schedule(f.handle)
	first := f.scheduler.dispatch_one()
	assert first.kind == .polled && first.work == 8
	assert f.original_state == (napi_listed | napi_sched)
	assert f.scheduler.has_work()
	second := f.scheduler.dispatch_one()
	assert second.kind == .polled && second.work == 3
	assert f.original_state == napi_listed
	assert !f.scheduler.has_work()
	f.retire_enabled()
}

fn test_napi_schedule_during_poll_is_not_lost() {
	mut f := napi_fixture()
	defer { free_napi_fixture(f) }
	f.mode = .missed_once
	assert f.scheduler.enable(f.handle)
	assert f.scheduler.schedule(f.handle)
	assert f.scheduler.dispatch_one().kind == .polled
	assert !f.first_complete
	assert f.scheduler.has_work()
	assert f.scheduler.dispatch_one().kind == .polled
	assert f.last_complete
	assert f.polls == 2
	f.retire_enabled()
}

fn test_napi_new_owner_after_completion_survives_old_callback() {
	mut f := napi_fixture()
	defer { free_napi_fixture(f) }
	f.mode = .reschedule_once
	assert f.scheduler.enable(f.handle)
	assert f.scheduler.schedule(f.handle)
	assert f.scheduler.dispatch_one().kind == .polled
	assert f.first_complete
	assert f.scheduler.has_work()
	assert f.original_state == (napi_listed | napi_sched)
	assert f.scheduler.dispatch_one().kind == .polled
	assert f.last_complete
	assert !f.scheduler.has_work()
	f.retire_enabled()}

fn test_napi_disable_drains_queued_poll_and_rejects_new_schedule() {
	mut f := napi_fixture()
	defer { free_napi_fixture(f) }
	assert f.scheduler.enable(f.handle)
	assert f.scheduler.schedule(f.handle)
	assert f.scheduler.disable_begin(f.handle)
	assert !f.scheduler.disable_begin(f.handle)
	assert !f.scheduler.disable_finish(f.handle)
	assert !f.scheduler.schedule(f.handle)
	assert f.scheduler.dispatch_one().kind == .polled
	assert f.polls == 1
	assert f.scheduler.disable_finish(f.handle)
	assert f.original_state == (napi_listed | napi_sched | napi_npsvc)
	assert f.scheduler.remove(f.handle)
	assert f.scheduler.end_epoch(f.epoch)
}

fn test_napi_disable_waits_actual_callback_return() {
	mut f := napi_fixture()
	defer { free_napi_fixture(f) }
	f.mode = .disable_during
	assert f.scheduler.enable(f.handle)
	assert f.scheduler.schedule(f.handle)
	assert f.scheduler.dispatch_one().kind == .polled
	assert f.last_complete
	assert f.scheduler.disable_finish(f.handle)
	assert f.scheduler.remove(f.handle)
	assert f.scheduler.end_epoch(f.epoch)
}

fn test_napi_full_budget_during_disable_completes_scheduler_owner() {
	mut f := napi_fixture()
	defer { free_napi_fixture(f) }
	f.mode = .disable_full
	assert f.scheduler.enable(f.handle)
	assert f.scheduler.schedule(f.handle)
	assert f.scheduler.dispatch_one().kind == .polled
	assert !f.scheduler.has_work()
	assert f.original_state == (napi_listed | napi_disable)
	assert f.scheduler.disable_finish(f.handle)
	assert f.scheduler.remove(f.handle)
	assert f.scheduler.end_epoch(f.epoch)
}

fn test_napi_prepare_disable_enqueue_race_drains() {
	mut f := napi_fixture()
	defer { free_napi_fixture(f) }
	assert f.scheduler.enable(f.handle)
	assert f.scheduler.prepare(f.handle)
	assert f.scheduler.disable_begin(f.handle)
	assert !f.scheduler.disable_finish(f.handle)
	assert f.scheduler.enqueue(f.handle)
	assert !f.scheduler.enqueue(f.handle)
	assert f.scheduler.dispatch_one().kind == .polled
	assert f.scheduler.disable_finish(f.handle)
	assert f.scheduler.remove(f.handle)
	assert f.scheduler.end_epoch(f.epoch)
}

fn test_napi_closed_epoch_drains_before_pointer_reuse() {
	mut f := napi_fixture()
	defer { free_napi_fixture(f) }
	assert f.scheduler.enable(f.handle)
	assert f.scheduler.prepare(f.handle)
	assert f.scheduler.end_epoch(f.epoch)
	assert !f.scheduler.schedule(f.handle)
	assert !f.scheduler.begin_epoch(f.epoch + 1)
	assert f.scheduler.enqueue(f.handle)
	assert f.scheduler.dispatch_one().kind == .polled
	assert f.scheduler.disable_finish(f.handle)
	old := f.handle
	assert f.scheduler.remove(old)
	assert f.scheduler.begin_epoch(f.epoch + 1)
	f.handle = f.scheduler.add(f.epoch + 1,
		NapiBinding{context: f, poll: fixture_poll, publish: napi_publish}, 8, napi_no_busy_poll) or {
		panic('add')
	}
	assert f.handle.slot == old.slot && f.handle.generation != old.generation
	assert !f.scheduler.prepare(old)
	assert !f.scheduler.enqueue(old)
	assert !f.scheduler.complete(old, 0)
	assert !f.scheduler.disable_begin(old)
	assert !f.scheduler.remove(old)
	assert f.scheduler.enable(f.handle)
	assert f.original_state == (napi_listed | napi_no_busy_poll)
	f.epoch++
	f.retire_enabled()
}

fn test_napi_invalid_poll_contract_is_reported_and_quarantined() {
	for mode in [PollMode.negative, .excess, .forget_complete, .complete_full]! {
		mut f := napi_fixture()
		f.mode = mode
		assert f.scheduler.enable(f.handle)
		assert f.scheduler.schedule(f.handle)
		assert f.scheduler.dispatch_one().kind == .contract_error
		assert !f.scheduler.has_work()
		assert !f.scheduler.schedule(f.handle)
		assert f.original_state == (napi_listed | napi_disable)
		assert f.scheduler.disable_finish(f.handle)
		assert !f.scheduler.enable(f.handle)
		assert f.scheduler.remove(f.handle)
		assert f.scheduler.end_epoch(f.epoch)
		free_napi_fixture(f)
	}
}

fn test_napi_capacity_unique_context_and_exhausted_generation() {
	mut f := napi_fixture()
	defer { free_napi_fixture(f) }
	binding := NapiBinding{context: f, poll: fixture_poll, publish: napi_publish}
	assert f.scheduler.add(f.epoch, binding, 8, 0) == none
	assert f.scheduler.add(f.epoch, binding, 0, 0) == none
	assert f.scheduler.add(f.epoch, binding, napi_max_weight + 1, 0) == none
	assert f.scheduler.add(f.epoch, binding, 8, napi_threaded) == none
	assert f.scheduler.remove(f.handle)
	mut peers := [napi_slots]NapiPeer{}
	mut handles := [napi_slots]NapiHandle{}
	for i in 0 .. napi_slots {
		peers[i].gate = unsafe { &f.gate }
		handles[i] = f.scheduler.add(f.epoch,
			NapiBinding{context: unsafe { &peers[i] }, poll: peer_poll, publish: peer_publish}, 1, 0) or {
			panic('capacity')
		}
		assert peers[i].state == (napi_listed | napi_sched | napi_npsvc)
	}
	assert f.scheduler.add(f.epoch, binding, 8, 0) == none
	for i in 0 .. napi_slots { assert f.scheduler.remove(handles[i]) }
	f.scheduler.slots[0].generation = ~u64(0)
	next := f.scheduler.add(f.epoch, binding, 8, 0) or { panic('generation') }
	assert next.slot != 0
	assert f.scheduler.remove(next)
	assert f.scheduler.end_epoch(f.epoch)
	assert !f.scheduler.begin_epoch(f.epoch)
	assert !f.scheduler.begin_epoch(0)
	assert f.scheduler.begin_epoch(~u64(0))
	assert f.scheduler.end_epoch(~u64(0))
	assert !f.scheduler.begin_epoch(1)
}

fn test_napi_normal_completion_wakes_synchronize_waiters() {
	mut f := napi_fixture()
	defer { free_napi_fixture(f) }
	assert f.scheduler.enable(f.handle)
	assert f.scheduler.schedule(f.handle)
	assert !f.scheduler.quiescent(f.handle)
	before := f.wakes
	assert f.scheduler.dispatch_one().kind == .polled
	assert f.scheduler.quiescent(f.handle)
	assert f.wakes > before
	f.retire_enabled()
}
