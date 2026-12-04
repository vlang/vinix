// SPDX-License-Identifier: GPL-2.0-only
module pcimsicore

// A byte-addressed PCI configuration model. Transport failures may happen
// before or after a write takes effect, as with a removed or failing device.
// These tests exercise the real transaction code, not a substitute policy.
struct ConfigWrite {
	offset u16
	width u8
	value u32
}

struct Fake {
mut:
	bytes [256]u8
	capability u16 = 0x40
	read_calls int
	write_calls int
	read_failure int
	write_failure int
	permanent_failure bool
	write_before_failure bool
	writes [64]ConfigWrite
	bad_access bool
	changed_live_message bool
}

fn put_value(mut fake Fake, offset u16, width u8, value u32) {
	for index in 0 .. int(width) {
		fake.bytes[int(offset) + index] = u8(value >> (index * 8))
	}
}

fn value_at(fake &Fake, offset u16, width u8) u32 {
	mut value := u32(0)
	for index in 0 .. int(width) {
		value |= u32(fake.bytes[int(offset) + index]) << (index * 8)
	}
	return value
}

fn fake_read(context voidptr, offset u16, width u8) (u32, i32) {
	mut fake := unsafe { &Fake(context) }
	fake.read_calls++
	if (width != 2 && width != 4) || u32(offset) + u32(width) > 256 || offset % width != 0 {
		fake.bad_access = true
		return 0, error_invalid
	}
	if fake.read_failure == fake.read_calls { return 0, -19 }
	return value_at(fake, offset, width), 0
}

fn fake_write(context voidptr, offset u16, width u8, value u32) i32 {
	mut fake := unsafe { &Fake(context) }
	fake.write_calls++
	if (width != 2 && width != 4) || u32(offset) + u32(width) > 256 || offset % width != 0 {
		fake.bad_access = true
		return error_invalid
	}
	if fake.write_calls <= fake.writes.len {
		fake.writes[fake.write_calls - 1] = ConfigWrite{offset, width, value}
	}
	control := u16(value_at(fake, fake.capability + 2, 2))
	if offset != fake.capability + 2 && control & enable_bit != 0 {
		fake.changed_live_message = true
	}
	failing := fake.write_failure > 0 && (fake.write_calls == fake.write_failure
		|| (fake.permanent_failure && fake.write_calls >= fake.write_failure))
	if !failing || fake.write_before_failure { put_value(mut fake, offset, width, value) }
	return if failing { i32(-19) } else { i32(0) }
}

fn config_for(fake &Fake) Config {
	return Config{
		context: unsafe { voidptr(fake) }
		read: fake_read
		write: fake_write
	}
}

fn fixture(wide bool, maskable bool) Fake {
	mut fake := Fake{}
	for index in 0 .. fake.bytes.len {
		fake.bytes[index] = u8((index * 37 + 11) & 0xff)
	}
	put_value(mut fake, fake.capability, 2, 0x05)
	// MMC=16 and an old, disabled MME=4. Preparing one vector must clear
	// MME; restoring must preserve it and all unrelated control bits.
	mut control := u16(0x28)
	if wide { control |= address_64_bit }
	if maskable { control |= per_vector_mask_bit }
	put_value(mut fake, fake.capability + 2, 2, control)
	put_value(mut fake, fake.capability + 4, 4, 0xfee02000)
	if wide { put_value(mut fake, fake.capability + 8, 4, 0x11223344) }
	data_offset := fake.capability + if wide { u16(12) } else { u16(8) }
	put_value(mut fake, data_offset, 2, 0x9a6b)
	if maskable {
		mask_offset := fake.capability + if wide { u16(16) } else { u16(12) }
		put_value(mut fake, mask_offset, 4, 0xa5a5a5a5)
		put_value(mut fake, mask_offset + 4, 4, 0x80000005)
	}
	return fake
}

fn message() Message {
	return Message{address_low: 0xfee03000, address_high: 0, data: 0x51}
}

fn test_prepare_enable_disable_restore_all_layouts() {
	for wide in [false, true]! {
		for maskable in [false, true]! {
			mut fake := fixture(wide, maskable)
			original := fake.bytes
			mut tx, status := prepare(config_for(unsafe { &fake }), fake.capability, message())
			assert status == 0
			assert tx.has_snapshot()
			assert tx.phase() == .prepared
			assert tx.irq_disabled()
			assert value_at(unsafe { &fake }, fake.capability + 2, 2) == u32(tx.control & ~u16(0x71))
			assert value_at(unsafe { &fake }, fake.capability + 4, 4) == message().address_low
			if wide {
				// Stale firmware high-address bits must be cleared even
				// when the new destination fits in 32 bits.
				assert value_at(unsafe { &fake }, fake.capability + 8, 4) == 0
			}
			assert value_at(unsafe { &fake }, tx.data_offset(), 2) == 0x51
			if maskable {
				assert value_at(unsafe { &fake }, tx.mask_offset(), 4) == (tx.mask | 1)
			}
			assert tx.enable() == 0
			assert tx.phase() == .enabled
			assert !tx.irq_disabled()
			assert (value_at(unsafe { &fake }, fake.capability + 2, 2) & 0x71) == 1
			if maskable {
				assert value_at(unsafe { &fake }, tx.mask_offset(), 4) == (tx.mask & ~u32(1))
			}
			before := fake.write_calls
			assert tx.enable() == 0
			assert fake.write_calls == before
			assert tx.disable() == 0
			assert tx.phase() == .disabled
			assert tx.irq_disabled()
			assert tx.enable() == 0
			assert tx.restore() == 0
			assert tx.phase() == .restored
			assert tx.irq_disabled()
			assert fake.bytes == original
			assert !fake.bad_access
			assert !fake.changed_live_message
			after := fake.write_calls
			assert tx.restore() == 0
			assert tx.disable() == 0
			assert fake.write_calls == after
			assert tx.enable() == error_invalid
			assert fake.write_calls == after
		}
	}
}

fn test_read_failures_do_not_change_configuration() {
	for wide in [false, true]! {
		for maskable in [false, true]! {
			count := 4 + (if wide { 1 } else { 0 }) + (if maskable { 1 } else { 0 })
			for failure in 1 .. count + 1 {
				mut fake := fixture(wide, maskable)
				fake.read_failure = failure
				original := fake.bytes
				tx, status := prepare(config_for(unsafe { &fake }), fake.capability, message())
				assert status == -19
				assert !tx.has_snapshot()
				assert fake.write_calls == 0
				assert fake.bytes == original
				assert !fake.bad_access
			}
		}
	}
}

fn test_every_preparation_write_failure_rolls_back_exactly() {
	for wide in [false, true]! {
		for maskable in [false, true]! {
			count := 3 + (if wide { 1 } else { 0 }) + (if maskable { 1 } else { 0 })
			for failure in 1 .. count + 1 {
				for applied in [false, true]! {
					mut fake := fixture(wide, maskable)
					fake.write_failure = failure
					fake.write_before_failure = applied
					original := fake.bytes
					tx, status := prepare(config_for(unsafe { &fake }), fake.capability, message())
					assert status == -19
					assert tx.has_snapshot()
					assert tx.phase() == .restored
					assert tx.irq_disabled()
					assert fake.bytes == original
					assert !fake.changed_live_message
					assert !fake.bad_access
				}
			}
		}
	}
}

fn test_enable_failure_after_side_effect_is_rolled_back() {
	for wide in [false, true]! {
		for maskable in [false, true]! {
			count := if maskable { 2 } else { 1 }
			for failure in 1 .. count + 1 {
				for applied in [false, true]! {
					mut fake := fixture(wide, maskable)
					original := fake.bytes
					mut tx, status := prepare(config_for(unsafe { &fake }), fake.capability, message())
					assert status == 0
					fake.write_failure = fake.write_calls + failure
					fake.write_before_failure = applied
					assert tx.enable() == -19
					assert tx.phase() == .restored
					assert tx.irq_disabled()
					assert fake.bytes == original
					assert !fake.changed_live_message
				}
			}
		}
	}
}

fn test_failed_rollback_remains_unknown_and_can_be_retried() {
	mut fake := fixture(true, true)
	original := fake.bytes
	fake.write_failure = 4
	fake.write_before_failure = true
	fake.permanent_failure = true
	mut tx, status := prepare(config_for(unsafe { &fake }), fake.capability, message())
	assert status == -19
	assert tx.has_snapshot()
	assert tx.phase() == .unknown
	assert !tx.irq_disabled()
	assert fake.bytes != original
	assert tx.enable() == error_invalid
	// A successful disable establishes quiescence but must not turn an
	// incompletely programmed message into a message safe to enable.
	fake.write_failure = 0
	assert tx.disable() == 0
	assert tx.irq_disabled()
	assert tx.phase() == .unknown
	assert tx.enable() == error_invalid
	assert tx.restore() == 0
	assert tx.phase() == .restored
	assert fake.bytes == original
}

fn test_each_restore_write_failure_never_reports_restored() {
	for wide in [false, true]! {
		for maskable in [false, true]! {
			count := 4 + (if wide { 1 } else { 0 }) + (if maskable { 1 } else { 0 })
			for failure in 1 .. count + 1 {
				mut fake := fixture(wide, maskable)
				original := fake.bytes
				mut tx, status := prepare(config_for(unsafe { &fake }), fake.capability, message())
				assert status == 0
				assert tx.enable() == 0
				fake.write_failure = fake.write_calls + failure
				fake.write_before_failure = true
				assert tx.restore() == -19
				assert tx.phase() == .unknown
				assert tx.irq_disabled() == (failure != 1 && failure != count)
				assert tx.enable() == error_invalid
				fake.write_failure = 0
				assert tx.restore() == 0
				assert fake.bytes == original
				assert !fake.changed_live_message
			}
		}
	}
}

fn test_invalid_and_owned_capabilities_are_refused_without_writes() {
	mut fake := fixture(true, true)
	original := fake.bytes
	for offset in [u16(0), 0x3c, 0x41, 0x100, 0xffff]! {
		tx, status := prepare(config_for(unsafe { &fake }), offset, message())
		assert status == error_invalid
		assert !tx.has_snapshot()
		assert fake.write_calls == 0
	}
	for control in [u16(0x0c), 0x0e, 0x10]! {
		put_value(mut fake, fake.capability + 2, 2, control)
		tx, status := prepare(config_for(unsafe { &fake }), fake.capability, message())
		assert status == error_invalid
		assert !tx.has_snapshot()
		assert fake.write_calls == 0
	}
	fake.bytes = original
	put_value(mut fake, fake.capability + 2, 2, value_at(unsafe { &fake }, fake.capability + 2, 2) | 1)
	tx, status := prepare(config_for(unsafe { &fake }), fake.capability, message())
	assert status == error_busy
	assert !tx.has_snapshot()
	assert fake.write_calls == 0
	// MSI-X is not interchangeable with MSI.
	put_value(mut fake, fake.capability, 2, 0x11)
	wrong, wrong_status := prepare(config_for(unsafe { &fake }), fake.capability, message())
	assert wrong_status == error_invalid
	assert !wrong.has_snapshot()
	assert fake.write_calls == 0
}

fn test_capability_extent_and_message_address_bounds() {
	for wide in [false, true]! {
		for maskable in [false, true]! {
			mut fake := fixture(wide, maskable)
			control := value_at(unsafe { &fake }, fake.capability + 2, 2)
			length := if maskable { if wide { 24 } else { 20 } } else { if wide { 14 } else { 10 } }
			last := u16((256 - length) & ~3)
			fake.capability = last
			put_value(mut fake, last, 2, 5)
			put_value(mut fake, last + 2, 2, control)
			mut tx, status := prepare(config_for(unsafe { &fake }), last, message())
			assert status == 0
			assert tx.restore() == 0
			assert !fake.bad_access
			before := fake.write_calls
			fake.capability = last + 4
			put_value(mut fake, last + 4, 2, 5)
			put_value(mut fake, last + 6, 2, control)
			refused, refused_status := prepare(config_for(unsafe { &fake }), last + 4, message())
			assert refused_status == error_invalid
			assert !refused.has_snapshot()
			assert fake.write_calls == before
			assert !fake.bad_access
		}
	}
	mut fake := fixture(false, false)
	for msg in [
		Message{address_low: 0xfee00001, data: 0x51},
		Message{address_low: 0xfee00000, address_high: 1, data: 0x51},
	]! {
		tx, status := prepare(config_for(unsafe { &fake }), fake.capability, msg)
		assert status == error_invalid
		assert !tx.has_snapshot()
		assert fake.write_calls == 0
	}
	mut empty := Transaction{}
	assert empty.enable() == error_invalid
	assert empty.disable() == error_invalid
	assert empty.restore() == error_invalid
	refused, status := prepare(Config{}, 0x40, message())
	assert status == error_invalid
	assert !refused.has_snapshot()
}
