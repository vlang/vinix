// SPDX-License-Identifier: GPL-2.0-only
module networkcore

fn test_packet_copies_borrowed_tx_and_busy_keeps_the_reference() {
	mut f := packet_fixture()
	defer { free_packet_fixture(f) }
	h := f.pool.allocate(f.epoch, .tx, 32) or { panic('allocate') }
	mut frame := [64]u8{}
	for i in 0 .. frame.len { frame[i] = u8(i) }
	assert f.pool.copy_frame(h, unsafe { &frame[0] }, 64)
	frame[0] = 255
	f.verdict = .busy
	backend := TxBackend{context: f, start: packet_tx}
	assert f.pool.transmit(h, backend) == .busy
	assert f.observed[0] == 0
	assert f.length == 64
	assert f.pool.stats().references == 1
	assert f.pool.stats().pins == 0
	view := f.pool.view(h) or { panic('view') }
	assert view.length == 64 && view.offset == 32
	assert unsafe { view.storage[view.offset + 63] } == 63
	f.verdict = .ok
	assert f.pool.transmit(h, backend) == .accepted
	assert f.tx_calls == 2
	assert f.pool.transmit(h, backend) == .rejected
	assert f.pool.release(h)
	assert !f.pool.release(h)
}

fn test_packet_synchronous_tx_completion_keeps_private_pin() {
	mut f := packet_fixture()
	defer { free_packet_fixture(f) }
	h := f.frame(.tx, 7)
	f.tx_release = true
	f.tx_pin_probe = true
	assert f.pool.transmit(h, TxBackend{context: f, start: packet_tx}) == .accepted
	assert !f.pool.release(h)
	replacement := f.frame(.tx, 8)
	assert replacement.slot == h.slot
	assert replacement.generation > h.generation
	assert !f.pool.release(h)
	assert f.pool.release(replacement)
}

fn test_packet_busy_cannot_resurrect_a_consumed_reference() {
	mut f := packet_fixture()
	defer { free_packet_fixture(f) }
	h := f.frame(.tx, 1)
	f.tx_release = true
	f.verdict = .busy
	assert f.pool.transmit(h, TxBackend{context: f, start: packet_tx}) == .contract_error
	assert f.pool.stats().live_packets == 0
	assert !f.pool.retain(h)
}

fn test_packet_epoch_waits_for_callback_and_driver_references() {
	mut f := packet_fixture()
	defer { free_packet_fixture(f) }
	h := f.frame(.tx, 2)
	f.tx_close = true
	assert f.pool.transmit(h, TxBackend{context: f, start: packet_tx}) == .accepted
	assert f.pool.begin_epoch() == 0
	assert f.pool.allocate(f.epoch, .tx, 0) == none
	assert f.pool.release(h)
	new_epoch := f.pool.begin_epoch()
	assert new_epoch == f.epoch + 1
	assert !f.pool.release(h)
	assert !f.pool.end_epoch(f.epoch)
	assert f.pool.end_epoch(new_epoch)
}

fn test_packet_rx_consumes_once_with_retained_reference() {
	mut f := packet_fixture()
	defer { free_packet_fixture(f) }
	h := f.frame(.rx, 9)
	assert f.pool.retain(h)
	f.rx_duplicate = true
	backend := RxBackend{context: f, input: packet_rx}
	assert f.pool.receive(h, f.epoch, backend) == .delivered
	assert f.rx_calls == 1
	assert f.observed[0] == 9 && f.observed[63] == 72
	assert f.pool.stats().references == 1
	assert f.pool.receive(h, f.epoch, backend) == .rejected
	assert f.pool.stats().references == 1
	assert f.pool.release(h)
	assert !f.pool.release(h)
}

fn test_packet_rx_drop_paths_release_exactly_once() {
	mut f := packet_fixture()
	defer { free_packet_fixture(f) }
	backend := RxBackend{context: f, input: packet_rx}
	wrong_epoch := f.frame(.rx, 0)
	assert f.pool.receive(wrong_epoch, f.epoch + 1, backend) == .dropped
	assert f.rx_calls == 0
	missing_backend := f.frame(.rx, 1)
	assert f.pool.receive(missing_backend, f.epoch, RxBackend{}) == .dropped
	empty := f.pool.allocate(f.epoch, .rx, u32(packet_storage_size)) or { panic('allocate') }
	assert f.pool.receive(empty, f.epoch, backend) == .dropped
	rejected := f.frame(.rx, 2)
	f.rx_accept = false
	assert f.pool.receive(rejected, f.epoch, backend) == .dropped
	assert f.rx_calls == 1
	closed := f.frame(.rx, 3)
	assert f.pool.end_epoch(f.epoch)
	assert f.pool.receive(closed, f.epoch, backend) == .dropped
	assert f.rx_calls == 1
	assert !f.pool.release(wrong_epoch)
	assert !f.pool.release(empty)
	assert !f.pool.release(closed)
}

fn test_packet_rx_illegal_consumer_release_does_not_double_free() {
	mut f := packet_fixture()
	defer { free_packet_fixture(f) }
	h := f.frame(.rx, 4)
	f.rx_illegal_release = true
	assert f.pool.receive(h, f.epoch, RxBackend{context: f, input: packet_rx}) == .contract_error
	assert f.pool.stats().live_packets == 0
	assert !f.pool.release(h)
}

fn test_packet_bounds_capacity_zeroing_and_stale_handles() {
	mut f := packet_fixture()
	defer { free_packet_fixture(f) }
	assert f.pool.allocate(f.epoch, .tx, u32(packet_storage_size + 1)) == none
	mut handles := [packet_slots]PacketHandle{}
	for i in 0 .. packet_slots {
		handles[i] = f.pool.allocate(f.epoch, .tx, 0) or { panic('capacity') }
	}
	assert f.pool.allocate(f.epoch, .tx, 0) == none
	assert f.pool.stats().live_packets == packet_slots
	h := handles[0]
	assert !f.pool.set_span(h, u32(packet_storage_size + 1), 0)
	assert !f.pool.set_span(h, 1, ~u32(0))
	assert f.pool.set_span(h, 4090, 6)
	mut frame := [64]u8{init: 0xa5}
	assert !f.pool.copy_frame(h, unsafe { &frame[0] }, 64)
	assert f.pool.set_span(h, 32, 0)
	assert f.pool.copy_frame(h, unsafe { &frame[0] }, 64)
	assert f.pool.release(h)
	replacement := f.pool.allocate(f.epoch, .tx, 32) or { panic('reuse') }
	assert replacement.slot == h.slot && replacement.generation != h.generation
	view := f.pool.view(replacement) or { panic('view') }
	for i in 0 .. packet_storage_size { assert unsafe { view.storage[i] } == 0 }
	assert !f.pool.release(h)
	assert !f.pool.release(PacketHandle{slot: -1, generation: 1, epoch: f.epoch})
	assert !f.pool.release(PacketHandle{slot: packet_slots, generation: 1, epoch: f.epoch})
	assert f.pool.release(replacement)
	for i in 1 .. packet_slots { assert f.pool.release(handles[i]) }
}

fn test_packet_reference_and_generation_exhaustion_never_wrap() {
	mut f := packet_fixture()
	defer { free_packet_fixture(f) }
	h := f.frame(.tx, 0)
	// Exclusive fixture access drives otherwise unreachable counter limits.
	f.pool.slots[h.slot].references = ~u32(0)
	assert !f.pool.retain(h)
	f.pool.slots[h.slot].references = 1
	assert f.pool.release(h)
	f.pool.slots[h.slot].generation = ~u64(0)
	next := f.pool.allocate(f.epoch, .tx, 0) or { panic('allocate') }
	assert next.slot != h.slot
	assert f.pool.release(next)
	assert f.pool.end_epoch(f.epoch)
	f.pool.epoch = ~u64(0)
	assert f.pool.begin_epoch() == 0
}

fn test_packet_repeated_receive_and_busy_retry_leave_no_live_storage() {
	mut f := packet_fixture()
	defer { free_packet_fixture(f) }
	tx := TxBackend{context: f, start: packet_tx}
	rx := RxBackend{context: f, input: packet_rx}
	for i in 0 .. 10000 {
		h := f.frame(.tx, u8(i & 127))
		f.verdict = .busy
		assert f.pool.transmit(h, tx) == .busy
		f.verdict = .ok
		assert f.pool.transmit(h, tx) == .accepted
		assert f.pool.release(h)
		r := f.frame(.rx, u8(i & 127))
		assert f.pool.receive(r, f.epoch, rx) == .delivered
		assert f.pool.stats().live_packets == 0
	}
	assert f.pool.stats().allocations == 20000
	assert f.pool.stats().reclaims == 20000
}
