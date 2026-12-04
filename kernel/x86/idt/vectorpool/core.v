// SPDX-License-Identifier: GPL-2.0-only
// Allocation policy shared by the native IDT and the host-side ownership tests.
// The caller supplies locking. A managed vector permanently belongs to the
// managed dispatch bank even between leases: an old pending interrupt must
// never enter an unrelated permanent driver's handler after reuse.
module vectorpool

pub const first_vector = u16(32)
pub const end_vector = u16(0xf0)
const max_generation = ~u64(0) >> 8

pub struct Lease {
pub:
	vector u8
	generation u64
}

pub fn (lease Lease) token() u64 {
	return (lease.generation << 8) | u64(lease.vector)
}

pub fn from_token(token u64) Lease {
	return Lease{ vector: u8(token), generation: token >> 8 }
}

pub struct Pool {
mut:
	permanent [4]u64
	managed_bank [4]u64
	leased [4]u64
	generations [256]u64
	next_permanent u16
}

fn occupied(bits [4]u64, vector u16) bool {
	return bits[vector >> 6] & (u64(1) << (vector & 63)) != 0
}

// Preserve the native allocator's ascending, non-reusable allocation order.
// Vectors ever exposed to managed IRQ dispatch cannot become permanent IRQs.
pub fn (mut pool Pool) allocate_permanent() ?u8 {
	// A zero-initialized global pool is valid without constructor execution.
	if pool.next_permanent < first_vector { pool.next_permanent = first_vector }
	for pool.next_permanent < end_vector {
		vector := pool.next_permanent
		pool.next_permanent++
		if occupied(pool.managed_bank, vector) { continue }
		pool.permanent[vector >> 6] |= u64(1) << (vector & 63)
		return u8(vector)
	}
	return none
}

// Managed leases start at the opposite end to keep old allocation order stable
// until both pools actually meet. Generation exhaustion retires that vector.
pub fn (mut pool Pool) allocate_managed() ?Lease {
	for vector := end_vector - 1; vector >= first_vector; vector-- {
		if occupied(pool.permanent, vector) || occupied(pool.leased, vector)
			|| pool.generations[vector] == max_generation {
			continue
		}
		pool.managed_bank[vector >> 6] |= u64(1) << (vector & 63)
		pool.leased[vector >> 6] |= u64(1) << (vector & 63)
		pool.generations[vector]++
		return Lease{ vector: u8(vector), generation: pool.generations[vector] }
	}
	return none
}

pub fn (pool &Pool) owns(lease Lease) bool {
	vector := u16(lease.vector)
	return vector >= first_vector && vector < end_vector
		&& lease.generation != 0 && lease.generation <= max_generation
		&& occupied(pool.leased, vector)
		&& pool.generations[vector] == lease.generation
}

// A stale or invented handle cannot free a later owner or a permanent vector.
pub fn (mut pool Pool) release(lease Lease) bool {
	if !pool.owns(lease) { return false }
	vector := u16(lease.vector)
	pool.leased[vector >> 6] &= ~(u64(1) << (vector & 63))
	return true
}
