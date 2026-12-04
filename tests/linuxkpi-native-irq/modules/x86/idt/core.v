// SPDX-License-Identifier: GPL-2.0-only
@[has_globals]
module idt
import x86.idt.vectorpool
__global (
	fixture_pool vectorpool.Pool
	fixture_dispatcher voidptr
)
pub fn fixture_reset() { fixture_pool = vectorpool.Pool{}; fixture_dispatcher = unsafe { nil } }
pub fn fixture_handler() voidptr { return fixture_dispatcher }
pub fn allocate_managed_vector(handler voidptr) ?vectorpool.Lease {
	if handler == unsafe { nil } || (fixture_dispatcher != unsafe { nil } && fixture_dispatcher != handler) { return none }
	lease := fixture_pool.allocate_managed() or { return none }
	fixture_dispatcher = handler
	return lease
}
pub fn release_managed_vector(lease vectorpool.Lease, handler voidptr) bool {
	if handler != fixture_dispatcher { return false }
	return fixture_pool.release(lease)
}
