// SPDX-License-Identifier: GPL-2.0-only
module pcimsixcore

// Fault-injecting config/MMIO transport around the actual transaction core.
// Writes can fail before or after changing hardware. No transaction policy is
// replaced by this model; it only supplies registers and records unsafe I/O.
struct Fake {
mut:
	config               [256]u8
	words                [max_table_entries * 4]u32
	capability           u16 = 0x40
	table_entries        u16 = 5
	requested            u16 = 0x15
	read_calls           int
	write_calls          int
	read_failure         int
	corrupt_read         int
	write_failure        int
	dropped_write        int
	permanent_failure    bool
	write_before_failure bool
	error                i32 = -19
	bad_access           bool
	changed_live_message bool
	unrequested_live     bool
}

fn config_put(mut fake Fake, offset u16, value u16) {
	fake.config[int(offset)] = u8(value)
	fake.config[int(offset) + 1] = u8(value >> 8)
}

fn config_at(fake &Fake, offset u16) u16 {
	return u16(fake.config[int(offset)]) | (u16(fake.config[int(offset) + 1]) << 8)
}

fn read_result(mut fake Fake, value u32) (u32, i32) {
	fake.read_calls++
	if fake.read_calls == fake.read_failure { return 0, fake.error }
	return if fake.read_calls == fake.corrupt_read { value ^ 1 } else { value }, 0
}

fn config_read(context voidptr, offset u16, width u8) (u32, i32) {
	mut fake := unsafe { &Fake(context) }
	if width != 2 || (offset != fake.capability && offset != fake.capability + 2) {
		fake.bad_access = true
		return 0, error_invalid
	}
	return read_result(mut fake, u32(config_at(fake, offset)))
}

fn write_fails(mut fake Fake) bool {
	fake.write_calls++
	return fake.write_failure > 0 && (fake.write_calls == fake.write_failure
		|| (fake.permanent_failure && fake.write_calls >= fake.write_failure))
}

fn observe(mut fake Fake) {
	control := config_at(fake, fake.capability + 2)
	if control & enable_bit == 0 || control & function_mask_bit != 0 { return }
	for index in 0 .. int(fake.table_entries) {
		if fake.words[index * 4 + 3] & 1 == 0 && fake.requested & (u16(1) << u16(index)) == 0 {
			fake.unrequested_live = true
		}
	}
}

fn config_write(context voidptr, offset u16, width u8, value u32) i32 {
	mut fake := unsafe { &Fake(context) }
	if width != 2 || offset != fake.capability + 2 || value > 0xffff {
		fake.bad_access = true
		return error_invalid
	}
	failing := write_fails(mut fake)
	if (!failing || fake.write_before_failure) && fake.write_calls != fake.dropped_write {
		if u16(value) & table_size_mask != config_at(fake, offset) & table_size_mask {
			fake.bad_access = true
		}
		config_put(mut fake, offset, u16(value))
		observe(mut fake)
	}
	return if failing { fake.error } else { i32(0) }
}

fn table_read(context voidptr, offset u32) (u32, i32) {
	mut fake := unsafe { &Fake(context) }
	if offset & 3 != 0 || offset >= u32(fake.table_entries) * 16
		|| offset >= u32(max_table_entries * 16) {
		fake.bad_access = true
		return 0, error_invalid
	}
	return read_result(mut fake, fake.words[int(offset / 4)])
}

fn table_write(context voidptr, offset u32, value u32) i32 {
	mut fake := unsafe { &Fake(context) }
	if offset & 3 != 0 || offset >= u32(fake.table_entries) * 16
		|| offset >= u32(max_table_entries * 16) {
		fake.bad_access = true
		return error_invalid
	}
	failing := write_fails(mut fake)
	if (!failing || fake.write_before_failure) && fake.write_calls != fake.dropped_write {
		control := config_at(fake, fake.capability + 2)
		index := int(offset / 16)
		if offset & 15 != 12 && control & enable_bit != 0 && control & function_mask_bit == 0
			&& fake.words[index * 4 + 3] & 1 == 0 {
			fake.changed_live_message = true
		}
		fake.words[int(offset / 4)] = value
		observe(mut fake)
	}
	return if failing { fake.error } else { i32(0) }
}

fn config_for(fake &Fake) Config {
	return Config{ context: unsafe { voidptr(fake) }, read: config_read, write: config_write }
}

fn table_for(fake &Fake) Table {
	return Table{ context: unsafe { voidptr(fake) }, read: table_read, write: table_write }
}

fn fixture(count u16, function_masked bool) Fake {
	mut fake := Fake{ table_entries: count }
	for index in 0 .. fake.config.len { fake.config[index] = u8(index * 37 + 11) }
	config_put(mut fake, fake.capability, 0x11)
	control := count - 1 | if function_masked { function_mask_bit } else { u16(0) }
	config_put(mut fake, fake.capability + 2, control)
	for index in 0 .. max_table_entries {
		fake.words[index * 4] = 0xfee00000 | (u32(index + 2) << 12)
		fake.words[index * 4 + 1] = 0x11223344 + u32(index)
		fake.words[index * 4 + 2] = 0x9000 + u32(index)
		fake.words[index * 4 + 3] = (u32(index) << 8) | u32(index & 1)
	}
	return fake
}

fn requests() [max_vectors]Request {
	return [
		Request{ table_index: 0, message: Message{ address_low: 0xfee05000, data: 0x4050 } },
		Request{ table_index: 2, message: Message{ address_low: 0xfee05000, data: 0x4051 } },
		Request{ table_index: 4, message: Message{ address_low: 0xfee05000, data: 0x4052 } },
	]!
}

fn check_safe(fake &Fake) {
	assert !fake.bad_access
	assert !fake.changed_live_message
	assert !fake.unrequested_live
}

fn test_five_entry_table_and_sequential_handler_publication() {
	for initially_masked in [false, true]! {
		mut fake := fixture(5, initially_masked)
		original_config := fake.config
		original_table := fake.words
		mut tx := Transaction{}
		status := prepare(mut tx, config_for(unsafe { &fake }), table_for(unsafe { &fake }),
			fake.capability, requests(), 3)
		assert status == 0 && tx.has_snapshot() && tx.table_count() == 5
		assert tx.phase() == .prepared && tx.irq_disabled()
		for index in 0 .. 5 {
			assert tx.vector_masked(u16(index))
		}
		for request in requests() {
			index := int(request.table_index) * 4
			assert fake.words[index] == request.message.address_low
			assert fake.words[index + 1] == 0
			assert fake.words[index + 2] == request.message.data
		}
		assert fake.words[4] == original_table[4]
		assert fake.words[5] == original_table[5]
		assert fake.words[6] == original_table[6]
		assert fake.words[12] == original_table[12]
		assert fake.words[13] == original_table[13]
		assert fake.words[14] == original_table[14]
		assert tx.enable() == 0 && tx.phase() == .enabled && !tx.irq_disabled()
		// Function enable alone cannot send any selected or firmware message.
		for index in 0 .. 5 {
			assert tx.vector_masked(u16(index))
		}
		before_enable := fake.write_calls
		assert tx.enable() == 0 && fake.write_calls == before_enable
		assert tx.unmask(0) == 0
		assert !tx.vector_masked(0) && tx.vector_masked(2) && tx.vector_masked(4)
		assert tx.unmask(2) == 0
		assert !tx.vector_masked(0) && !tx.vector_masked(2) && tx.vector_masked(4)
		assert tx.unmask(4) == 0
		assert tx.vector_masked(1) && tx.vector_masked(3)
		before_invalid := fake.write_calls
		assert tx.unmask(1) == error_invalid && tx.mask(3) == error_invalid
		assert tx.unmask(8) == error_invalid && tx.mask(0xffff) == error_invalid
		assert fake.write_calls == before_invalid
		assert tx.mask(0) == 0 && tx.mask(2) == 0 && tx.mask(4) == 0
		before_mask := fake.write_calls
		assert tx.mask(0) == 0 && fake.write_calls == before_mask
		assert tx.disable() == 0 && tx.irq_disabled() && tx.phase() == .disabled
		assert tx.unmask(0) == error_invalid
		assert tx.enable() == 0
		for index in 0 .. 5 {
			assert tx.vector_masked(u16(index))
		}
		assert tx.restore() == 0 && tx.phase() == .restored && tx.irq_disabled()
		assert fake.config == original_config && fake.words == original_table
		after := fake.write_calls
		assert tx.restore() == 0 && tx.disable() == 0
		assert tx.enable() == error_invalid && tx.mask(0) == error_invalid
		assert fake.write_calls == after
		check_safe(unsafe { &fake })
	}
}

fn test_validation_rejects_without_writes() {
	mut fake := fixture(5, false)
	for offset in [u16(0), 0x3c, 0x41, 0xf8, 0xffff]! {
		mut tx := Transaction{}
		status := prepare(mut tx, config_for(unsafe { &fake }), table_for(unsafe { &fake }), offset, requests(), 3)
		assert status == error_invalid && !tx.has_snapshot() && tx.table_count() == 0
	}
	for count in [u16(0), 4, 0xffff]! {
		mut tx := Transaction{}
		status := prepare(mut tx, config_for(unsafe { &fake }), table_for(unsafe { &fake }), fake.capability, requests(), count)
		assert status == error_invalid && !tx.has_snapshot()
	}
	mut duplicate := requests()
	duplicate[1] = duplicate[0]
	mut rejected_1 := Transaction{}
	duplicate_status := prepare(mut rejected_1, config_for(unsafe { &fake }), table_for(unsafe { &fake }), fake.capability, duplicate, 3)
	assert duplicate_status == error_invalid
	mut invalid := requests()
	invalid[1] = Request{ table_index: 8, message: Message{ address_low: 0xfee00000 } }
	mut rejected_2 := Transaction{}
	index_status := prepare(mut rejected_2, config_for(unsafe { &fake }), table_for(unsafe { &fake }), fake.capability, invalid, 3)
	assert index_status == error_invalid
	invalid[1] = Request{ table_index: 1, message: Message{ address_low: 0xfee00001 } }
	mut rejected_3 := Transaction{}
	address_status := prepare(mut rejected_3, config_for(unsafe { &fake }), table_for(unsafe { &fake }), fake.capability, invalid, 3)
	assert address_status == error_invalid
	mut rejected_4 := Transaction{}
	config_status := prepare(mut rejected_4, Config{}, table_for(unsafe { &fake }), fake.capability, requests(), 3)
	mut rejected_5 := Transaction{}
	table_status := prepare(mut rejected_5, config_for(unsafe { &fake }), Table{}, fake.capability, requests(), 3)
	assert config_status == error_invalid && table_status == error_invalid
	config_put(mut fake, fake.capability + 2, 4 | enable_bit)
	mut owned := Transaction{}
	owned_status := prepare(mut owned, config_for(unsafe { &fake }), table_for(unsafe { &fake }), fake.capability, requests(), 3)
	assert owned_status == error_busy && !owned.has_snapshot()
	config_put(mut fake, fake.capability + 2, 8)
	mut oversized := Transaction{}
	oversized_status := prepare(mut oversized, config_for(unsafe { &fake }), table_for(unsafe { &fake }), fake.capability, requests(), 3)
	assert oversized_status == error_unsupported && !oversized.has_snapshot()
	config_put(mut fake, fake.capability + 2, 2)
	mut rejected_6 := Transaction{}
	range_status := prepare(mut rejected_6, config_for(unsafe { &fake }), table_for(unsafe { &fake }), fake.capability, requests(), 3)
	assert range_status == error_invalid
	config_put(mut fake, fake.capability, 0x05)
	mut rejected_7 := Transaction{}
	wrong_capability := prepare(mut rejected_7, config_for(unsafe { &fake }), table_for(unsafe { &fake }), fake.capability, requests(), 3)
	assert wrong_capability == error_invalid
	assert fake.write_calls == 0
	check_safe(unsafe { &fake })
}

fn test_snapshot_read_failures_make_no_changes() {
	for failure in 1 .. 23 {
		mut fake := fixture(5, false)
		original_config := fake.config
		original_table := fake.words
		fake.read_failure = failure
		mut tx := Transaction{}
		status := prepare(mut tx, config_for(unsafe { &fake }), table_for(unsafe { &fake }), fake.capability, requests(), 3)
		assert status == -19 && !tx.has_snapshot() && tx.table_count() == 0
		assert fake.write_calls == 0
		assert fake.config == original_config && fake.words == original_table
		check_safe(unsafe { &fake })
	}
}

fn test_prepare_never_replaces_an_owned_snapshot() {
	for phase in [Phase.prepared, .enabled, .disabled, .restored, .unknown]! {
		mut fake := fixture(5, false)
		original_config := fake.config
		original_table := fake.words
		mut tx := Transaction{}
		assert prepare(mut tx, config_for(unsafe { &fake }), table_for(unsafe { &fake }),
			fake.capability, requests(), 3) == 0
		if phase != .prepared {
			assert tx.enable() == 0
		}
		if phase == .disabled {
			assert tx.disable() == 0
		}
		if phase == .restored {
			assert tx.restore() == 0
		}
		if phase == .unknown {
			fake.write_failure = fake.write_calls + 1
			assert tx.unmask(0) == -19
			fake.write_failure = 0
		}
		assert tx.phase() == phase
		reads := fake.read_calls
		writes := fake.write_calls
		assert prepare(mut tx, Config{}, Table{}, 0, requests(), 0) == error_busy
		assert fake.read_calls == reads && fake.write_calls == writes
		assert tx.has_snapshot() && tx.table_count() == 5 && tx.phase() == phase
		assert tx.restore() == 0
		assert fake.config == original_config && fake.words == original_table
		check_safe(unsafe { &fake })
	}
}

fn test_each_prepare_write_failure_rolls_back_before_or_after_effect() {
	for failure in 1 .. 16 {
		for applied in [false, true]! {
			mut fake := fixture(5, false)
			original_config := fake.config
			original_table := fake.words
			fake.write_failure = failure
			fake.write_before_failure = applied
			mut tx := Transaction{}
			status := prepare(mut tx, config_for(unsafe { &fake }), table_for(unsafe { &fake }), fake.capability, requests(), 3)
			assert status == -19 && tx.has_snapshot() && tx.table_count() == 5
			assert tx.phase() == .restored && tx.irq_disabled()
			assert fake.config == original_config && fake.words == original_table
			check_safe(unsafe { &fake })
		}
	}
}

fn test_prepare_readback_failures_and_mismatches_roll_back() {
	for failure in 1 .. 16 {
		for mismatch in [false, true]! {
			mut fake := fixture(5, false)
			original_config := fake.config
			original_table := fake.words
			if mismatch {
				fake.corrupt_read = 22 + failure
			} else {
				fake.read_failure = 22 + failure
			}
			mut tx := Transaction{}
			status := prepare(mut tx, config_for(unsafe { &fake }), table_for(unsafe { &fake }), fake.capability, requests(), 3)
			assert status == if mismatch { error_io } else { i32(-19) }
			assert tx.phase() == .restored && tx.irq_disabled()
			assert fake.config == original_config && fake.words == original_table
			check_safe(unsafe { &fake })
		}
	}
	for failure in [1, 7]! {
		mut fake := fixture(5, false)
		original_config := fake.config
		original_table := fake.words
		fake.dropped_write = failure
		mut tx := Transaction{}
		status := prepare(mut tx, config_for(unsafe { &fake }), table_for(unsafe { &fake }), fake.capability, requests(), 3)
		assert status == error_io && tx.phase() == .restored
		assert fake.config == original_config && fake.words == original_table
		check_safe(unsafe { &fake })
	}
}

fn test_failed_rollback_retains_snapshot_and_only_checked_restore_releases_it() {
	mut fake := fixture(5, false)
	original_config := fake.config
	original_table := fake.words
	fake.write_failure = 4
	fake.write_before_failure = true
	fake.permanent_failure = true
	mut tx := Transaction{}
	status := prepare(mut tx, config_for(unsafe { &fake }), table_for(unsafe { &fake }), fake.capability, requests(), 3)
	assert status == -19 && tx.has_snapshot() && tx.table_count() == 5
	assert tx.phase() == .unknown && !tx.irq_disabled()
	assert tx.enable() == error_invalid && tx.unmask(0) == error_invalid
	fake.write_failure = 0
	assert tx.disable() == 0 && tx.irq_disabled() && tx.phase() == .unknown
	assert tx.mask(4) == 0 && tx.vector_masked(4) && tx.phase() == .unknown
	assert tx.enable() == error_invalid
	assert tx.restore() == 0 && tx.phase() == .restored
	assert fake.config == original_config && fake.words == original_table
	check_safe(unsafe { &fake })
}

fn test_every_restore_write_failure_retains_unknown_state() {
	for failure in 1 .. 28 {
		for applied in [false, true]! {
			mut fake := fixture(5, false)
			original_config := fake.config
			original_table := fake.words
			mut tx := Transaction{}
			status := prepare(mut tx, config_for(unsafe { &fake }), table_for(unsafe { &fake }), fake.capability, requests(), 3)
			assert status == 0 && tx.enable() == 0 && tx.unmask(0) == 0
			fake.write_failure = fake.write_calls + failure
			fake.write_before_failure = applied
			assert tx.restore() == -19
			assert tx.phase() == .unknown && tx.has_snapshot() && tx.table_count() == 5
			assert tx.irq_disabled() == (failure != 1 && failure != 27)
			assert tx.enable() == error_invalid && tx.unmask(0) == error_invalid
			fake.write_failure = 0
			assert tx.restore() == 0 && tx.phase() == .restored
			assert fake.config == original_config && fake.words == original_table
			check_safe(unsafe { &fake })
		}
	}
}

fn test_enable_failures_restore_all_entries() {
	for applied in [false, true]! {
		mut fake := fixture(5, false)
		original_config := fake.config
		original_table := fake.words
		mut tx := Transaction{}
		status := prepare(mut tx, config_for(unsafe { &fake }), table_for(unsafe { &fake }), fake.capability, requests(), 3)
		assert status == 0
		fake.write_failure = fake.write_calls + 1
		fake.write_before_failure = applied
		assert tx.enable() == -19
		assert tx.phase() == .restored && tx.irq_disabled()
		assert fake.config == original_config && fake.words == original_table
		check_safe(unsafe { &fake })
	}
}

fn test_per_vector_failure_preserves_other_live_callbacks() {
	for masking in [false, true]! {
		for applied in [false, true]! {
			mut fake := fixture(5, false)
			original_config := fake.config
			original_table := fake.words
			mut tx := Transaction{}
			status := prepare(mut tx, config_for(unsafe { &fake }), table_for(unsafe { &fake }), fake.capability, requests(), 3)
			assert status == 0 && tx.enable() == 0 && tx.unmask(0) == 0
			if masking {
				assert tx.unmask(2) == 0
			}
			live_control := config_at(unsafe { &fake }, fake.capability + 2)
			before := fake.write_calls
			fake.write_failure = before + 1
			fake.write_before_failure = applied
			result := if masking { tx.mask(2) } else { tx.unmask(2) }
			assert result == -19 && fake.write_calls == before + 1
			assert tx.phase() == .unknown && !tx.irq_disabled() && !tx.vector_masked(2)
			// No implicit group restore may rewrite the still-live vector0.
			assert config_at(unsafe { &fake }, fake.capability + 2) == live_control
			assert fake.words[0] == 0xfee05000 && fake.words[2] == 0x4050
			assert fake.words[3] & 1 == 0
			fake.write_failure = 0
			assert tx.mask(2) == 0 && tx.vector_masked(2) && tx.phase() == .unknown
			assert tx.enable() == error_invalid && tx.unmask(0) == error_invalid
			assert tx.disable() == 0 && tx.irq_disabled() && tx.phase() == .unknown
			assert tx.restore() == 0
			assert fake.config == original_config && fake.words == original_table
			check_safe(unsafe { &fake })
		}
	}
}

fn test_small_and_maximum_table_bounds() {
	for count in [u16(1), 8]! {
		mut fake := fixture(count, false)
		fake.requested = 1
		original_config := fake.config
		original_table := fake.words
		mut tx := Transaction{}
		status := prepare(mut tx, config_for(unsafe { &fake }), table_for(unsafe { &fake }), fake.capability, requests(), 1)
		assert status == 0 && tx.table_count() == count
		assert tx.enable() == 0 && tx.unmask(0) == 0
		for index in 1 .. int(count) {
			assert tx.vector_masked(u16(index))
		}
		assert tx.restore() == 0
		assert fake.config == original_config && fake.words == original_table
		check_safe(unsafe { &fake })
	}
}

fn test_transport_positive_errors_never_report_success() {
	mut fake := fixture(5, false)
	fake.error = 19
	fake.write_failure = 1
	mut tx := Transaction{}
	status := prepare(mut tx, config_for(unsafe { &fake }), table_for(unsafe { &fake }), fake.capability, requests(), 3)
	assert status == error_io && tx.phase() == .restored
	check_safe(unsafe { &fake })
}

fn test_function_readback_failures_never_claim_quiescence() {
	for disabling in [false, true]! {
		for mismatch in [false, true]! {
			mut fake := fixture(5, false)
			original_config := fake.config
			original_table := fake.words
			mut tx := Transaction{}
			status := prepare(mut tx, config_for(unsafe { &fake }), table_for(unsafe { &fake }), fake.capability, requests(), 3)
			assert status == 0
			if disabling {
				assert tx.enable() == 0 && tx.unmask(0) == 0
			}
			if mismatch {
				fake.corrupt_read = fake.read_calls + 1
			} else {
				fake.read_failure = fake.read_calls + 1
			}
			result := if disabling { tx.disable() } else { tx.enable() }
			assert result == if mismatch { error_io } else { i32(-19) }
			if disabling {
				assert tx.phase() == .unknown && !tx.irq_disabled()
				assert tx.unmask(0) == error_invalid
				assert tx.disable() == 0 && tx.phase() == .unknown && tx.irq_disabled()
				assert tx.restore() == 0
			} else {
				assert tx.phase() == .restored && tx.irq_disabled()
			}
			assert fake.config == original_config && fake.words == original_table
			check_safe(unsafe { &fake })
		}
	}
}

fn test_vector_readback_failure_retains_callback_ownership() {
	for masking in [false, true]! {
		for mismatch in [false, true]! {
			mut fake := fixture(5, false)
			original_config := fake.config
			original_table := fake.words
			mut tx := Transaction{}
			status := prepare(mut tx, config_for(unsafe { &fake }), table_for(unsafe { &fake }), fake.capability, requests(), 3)
			assert status == 0 && tx.enable() == 0 && tx.unmask(0) == 0
			if masking {
				assert tx.unmask(2) == 0
			}
			if mismatch {
				fake.corrupt_read = fake.read_calls + 1
			} else {
				fake.read_failure = fake.read_calls + 1
			}
			result := if masking { tx.mask(2) } else { tx.unmask(2) }
			assert result == if mismatch { error_io } else { i32(-19) }
			assert tx.phase() == .unknown && !tx.vector_masked(2)
			assert fake.words[3] & 1 == 0 && fake.words[2] == 0x4050
			assert tx.mask(2) == 0 && tx.vector_masked(2) && tx.phase() == .unknown
			assert tx.unmask(2) == error_invalid
			assert tx.restore() == 0
			assert fake.config == original_config && fake.words == original_table
			check_safe(unsafe { &fake })
		}
	}
}

fn test_each_restore_readback_failure_requires_checked_retry() {
	for failure in 1 .. 28 {
		mut fake := fixture(5, false)
		original_config := fake.config
		original_table := fake.words
		mut tx := Transaction{}
		status := prepare(mut tx, config_for(unsafe { &fake }), table_for(unsafe { &fake }), fake.capability, requests(), 3)
		assert status == 0 && tx.enable() == 0 && tx.unmask(0) == 0
		fake.read_failure = fake.read_calls + failure
		assert tx.restore() == -19 && tx.phase() == .unknown && tx.has_snapshot()
		assert tx.irq_disabled() == (failure != 1 && failure != 27)
		assert tx.enable() == error_invalid
		assert tx.restore() == 0 && tx.phase() == .restored
		assert fake.config == original_config && fake.words == original_table
		check_safe(unsafe { &fake })
	}
}
