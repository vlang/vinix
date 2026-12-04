// SPDX-License-Identifier: GPL-2.0-only
module networkcore

struct TestGate {
mut:
	depth int
	enters u64
	leaves u64
}

fn test_enter(context voidptr) u64 {
	mut g := unsafe { &TestGate(context) }
	assert g.depth == 0
	g.depth = 1
	g.enters++
	return 0x1234
}

fn test_leave(context voidptr, flags u64) {
	mut g := unsafe { &TestGate(context) }
	assert g.depth == 1
	assert flags == 0x1234
	g.depth = 0
	g.leaves++
}

struct PacketFixture {
mut:
	gate TestGate
	pool &PacketPool = unsafe { nil }
	epoch u64
	handle PacketHandle
	verdict TxVerdict
	tx_calls int
	rx_calls int
	tx_release bool
	tx_pin_probe bool
	tx_close bool
	rx_accept bool = true
	rx_duplicate bool
	rx_illegal_release bool
	observed [max_frame_size]u8
	length u32
}

fn packet_fixture() &PacketFixture {
	mut f := &PacketFixture{}
	f.pool = &PacketPool{}
	assert f.pool.initialize(Gate{
		context: unsafe { &f.gate }
		enter: test_enter
		leave: test_leave
	})
	f.epoch = f.pool.begin_epoch()
	assert f.epoch == 1
	return f
}

fn free_packet_fixture(f &PacketFixture) {
	mut pool := f.pool
	stats := pool.stats()
	assert stats.live_packets == 0
	assert stats.references == 0
	assert stats.pins == 0
	assert stats.allocations == stats.reclaims
	assert f.gate.depth == 0
	assert f.gate.enters == f.gate.leaves
	unsafe {
		free(f.pool)
		free(f)
	}
}

fn (mut f PacketFixture) frame(kind PacketKind, tag u8) PacketHandle {
	h := f.pool.allocate(f.epoch, kind, 32) or { panic('packet allocation failed') }
	mut data := [64]u8{}
	for i in 0 .. data.len { data[i] = tag + u8(i) }
	assert f.pool.copy_frame(h, unsafe { &data[0] }, u32(data.len))
	f.handle = h
	return h
}

fn packet_tx(context voidptr, h PacketHandle, data &u8, length u32) TxVerdict {
	mut f := unsafe { &PacketFixture(context) }
	assert f.gate.depth == 0
	f.tx_calls++
	f.length = length
	for i in u32(0) .. length { f.observed[i] = unsafe { data[i] } }
	if f.tx_release {
		assert f.pool.release(h)
		assert !f.pool.release(h)
		assert !f.pool.retain(h)
	}
	if f.tx_close {
		assert f.pool.end_epoch(f.epoch)
		assert f.pool.begin_epoch() == 0
	}
	if f.tx_pin_probe {
		stats := f.pool.stats()
		assert stats.pins == 1
		assert stats.live_packets == 1
		assert stats.references == 0
		probe := f.pool.allocate(f.epoch, .tx, 0) or { panic('probe allocation failed') }
		assert probe.slot != h.slot
		assert f.pool.release(probe)
	}
	return f.verdict
}

fn packet_rx(context voidptr, epoch u64, data &u8, length u32) bool {
	mut f := unsafe { &PacketFixture(context) }
	assert f.gate.depth == 0
	assert epoch == f.epoch
	f.rx_calls++
	f.length = length
	for i in u32(0) .. length { f.observed[i] = unsafe { data[i] } }
	if f.rx_duplicate {
		assert f.pool.receive(f.handle, epoch, RxBackend{context: f, input: packet_rx}) == .rejected
	}
	if f.rx_illegal_release { assert f.pool.release(f.handle) }
	return f.rx_accept
}

enum PollMode {
	complete
	full_once
	full_always
	missed_once
	reschedule_once
	disable_during
	disable_full
	negative
	excess
	forget_complete
	complete_full
}

struct NapiFixture {
mut:
	gate TestGate
	scheduler &NapiScheduler = unsafe { nil }
	handle NapiHandle
	epoch u64 = 1
	mode PollMode
	polls int
	wakes int
	publishes int
	original_state u64
	first_complete bool
	last_complete bool
}

fn napi_publish(context voidptr, state u64) {
	mut f := unsafe { &NapiFixture(context) }
	assert f.gate.depth == 1
	f.original_state = state
	f.publishes++
}

fn napi_wake(context voidptr) {
	mut f := unsafe { &NapiFixture(context) }
	assert f.gate.depth == 0
	f.wakes++
}

fn fixture_poll(context voidptr, budget int) int {
	mut f := unsafe { &NapiFixture(context) }
	assert f.gate.depth == 0
	assert budget == 8
	f.polls++
	// A reentrant worker cannot poll the same still-running instance.
	assert f.scheduler.dispatch_one().kind == .idle
	match f.mode {
		.negative { return -1 }
		.excess { return budget + 1 }
		.forget_complete { return 1 }
		.full_always { return budget }
		.full_once { if f.polls == 1 { return budget } }
		.disable_full {
			assert f.scheduler.disable_begin(f.handle)
			return budget
		}
		.disable_during {
			assert f.scheduler.disable_begin(f.handle)
			assert !f.scheduler.disable_finish(f.handle)
		}
		.missed_once {
			if f.polls == 1 { assert !f.scheduler.schedule(f.handle) }
		}
		else {}
	}
	f.last_complete = f.scheduler.complete(f.handle, 3)
	assert !f.scheduler.quiescent(f.handle)
	if f.polls == 1 { f.first_complete = f.last_complete }
	if f.mode == .complete_full { return budget }
	if f.mode == .disable_during {
		assert !f.scheduler.disable_finish(f.handle)
		assert !f.scheduler.remove(f.handle)
	}
	if f.mode == .reschedule_once && f.polls == 1 {
		assert f.last_complete
		assert f.scheduler.schedule(f.handle)
		// The first invocation must not clear the second scheduling owner.
		assert !f.scheduler.complete(f.handle, 0)
	}
	return 3
}

fn napi_fixture() &NapiFixture {
	mut f := &NapiFixture{}
	f.scheduler = &NapiScheduler{}
	assert f.scheduler.initialize(
		Gate{context: unsafe { &f.gate }, enter: test_enter, leave: test_leave},
		NapiWake{context: f, signal: napi_wake})
	assert f.scheduler.begin_epoch(f.epoch)
	f.handle = f.scheduler.add(f.epoch,
		NapiBinding{context: f, poll: fixture_poll, publish: napi_publish}, 8, 0) or {
		panic('NAPI allocation failed')
	}
	return f
}

fn free_napi_fixture(f &NapiFixture) {
	assert f.scheduler.count == 0
	assert f.gate.depth == 0
	assert f.gate.enters == f.gate.leaves
	unsafe {
		free(f.scheduler)
		free(f)
	}
}

fn (mut f NapiFixture) retire_enabled() {
	assert f.scheduler.disable_begin(f.handle)
	assert f.scheduler.disable_finish(f.handle)
	assert f.scheduler.remove(f.handle)
	assert f.scheduler.end_epoch(f.epoch)
}

struct NapiPeer {
mut:
	gate &TestGate = unsafe { nil }
	state u64
}

fn peer_publish(context voidptr, state u64) {
	mut p := unsafe { &NapiPeer(context) }
	assert p.gate.depth == 1
	p.state = state
}

fn peer_poll(_ voidptr, _ int) int {
	panic('disabled NAPI must not be polled')
}
