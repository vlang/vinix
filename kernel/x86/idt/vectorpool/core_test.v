// SPDX-License-Identifier: GPL-2.0-only
module vectorpool

fn test_permanent_order_and_exhaustion() {
	mut pool := Pool{}
	for vector in first_vector .. end_vector {
		assert pool.allocate_permanent() or { panic('early exhaustion') } == u8(vector)
	}
	if _ := pool.allocate_permanent() { assert false }
	if _ := pool.allocate_managed() { assert false }
	assert !pool.release(Lease{ vector: 32, generation: 1 })
}

fn test_managed_reuse_rejects_old_and_duplicate_handles() {
	mut pool := Pool{}
	first := pool.allocate_managed() or { panic('no vector') }
	assert first.vector == 0xef
	assert first.generation == 1
	assert pool.owns(first)
	assert from_token(first.token()) == first
	assert pool.release(first)
	assert !pool.owns(first)
	assert !pool.release(first)
	second := pool.allocate_managed() or { panic('no replacement') }
	assert second.vector == first.vector
	assert second.generation == first.generation + 1
	assert !pool.release(first)
	assert pool.owns(second)
	assert pool.release(second)
}

fn test_released_bank_is_never_repurposed_as_a_native_irq() {
	mut pool := Pool{}
	managed := pool.allocate_managed() or { panic('no vector') }
	assert pool.release(managed)
	for vector in first_vector .. end_vector - 1 {
		assert pool.allocate_permanent() or { panic('early exhaustion') } == u8(vector)
	}
	if _ := pool.allocate_permanent() { assert false }
	reused := pool.allocate_managed() or { panic('bank disappeared') }
	assert reused.vector == managed.vector
	assert reused.generation == 2
}

fn test_mixed_owners_are_disjoint_and_managed_exhaustion_is_fallible() {
	mut pool := Pool{}
	for expected in first_vector .. first_vector + 17 {
		assert pool.allocate_permanent() or { panic('no native vector') } == u8(expected)
	}
	mut leases := [208]Lease{}
	mut count := 0
	for {
		lease := pool.allocate_managed() or { break }
		assert u16(lease.vector) >= first_vector + 17
		for old in leases[..count] { assert old.vector != lease.vector }
		leases[count] = lease
		count++
	}
	assert count == int(end_vector - first_vector) - 17
	if _ := pool.allocate_permanent() { assert false }
	for index in 0 .. count { assert pool.release(leases[index]) }
	for _ in 0 .. count {
		lease := pool.allocate_managed() or { panic('leaked lease') }
		assert lease.generation == 2
	}
	if _ := pool.allocate_managed() { assert false }
}

fn test_invalid_handles_and_generation_exhaustion() {
	mut pool := Pool{}
	assert !pool.owns(Lease{})
	assert !pool.release(from_token(1))
	assert !pool.release(Lease{ vector: 31, generation: 1 })
	assert !pool.release(Lease{ vector: 0xf0, generation: 1 })
	last := pool.allocate_managed() or { panic('no vector') }
	assert pool.release(last)
	// Advance only the test fixture to the final representable generation.
	pool.generations[last.vector] = max_generation - 1
	final_lease := pool.allocate_managed() or { panic('no final lease') }
	assert final_lease.vector == last.vector
	assert final_lease.generation == max_generation
	assert from_token(final_lease.token()) == final_lease
	assert pool.release(final_lease)
	next := pool.allocate_managed() or { panic('no next vector') }
	assert next.vector == last.vector - 1
	assert next.generation == 1
	assert !pool.release(final_lease)
}
