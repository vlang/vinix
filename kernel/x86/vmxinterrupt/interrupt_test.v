module vmxinterrupt

fn test_all_vectors_are_encoded_and_consumed_once() {
	mut pending := Pending{}
	for vector in 0 .. 256 {
		assert !pending.waiting()
		assert pending.prepare(0x202, 0, 0) == Entry{}
		assert pending.queue(u8(vector))
		assert !pending.queue(u8(vector + 1))
		entry := pending.prepare(0x202, 0, 0)
		assert entry == Entry{ information: 0x80000000 | u32(vector) }
		pending.complete(entry, 30, 0)
	}
	assert !pending.waiting()
}

fn test_interrupt_window_requires_if_and_no_interrupt_shadow() {
	mut pending := Pending{}
	assert pending.queue(0x31)
	for activity in [u64(0), 1]! {
		for blocking in u64(0) .. 16 {
			assert pending.prepare(2, blocking, activity) == Entry{ window: true }
			entry := pending.prepare(0x202, blocking, activity)
			if blocking & 3 != 0 {
				assert entry == Entry{ window: true }
				pending.complete(entry, 7, 0)
			} else {
				assert entry == Entry{ information: 0x80000031 }
			}
			assert pending.waiting()
		}
	}
	for activity in [u64(2), 3]! {
		assert pending.prepare(0x202, 0, activity) == Entry{}
		assert pending.prepare(2, 1, activity) == Entry{}
	}
}

fn test_failed_entry_and_matching_vectoring_retain_interrupt() {
	mut pending := Pending{}
	assert pending.queue(0x31)
	entry := pending.prepare(0x202, 0, 0)
	pending.complete(entry, 0x80000021, 0)
	assert pending.waiting()
	pending.complete(entry, 48, 0x80000031)
	assert pending.waiting()
	assert pending.prepare(0x202, 0, 0) == entry
	pending.complete(entry, 48, 0x80000331)
	assert !pending.waiting()
	assert pending.queue(0x31)
	pending.complete(entry, 48, 0x31)
	assert !pending.waiting()
}
