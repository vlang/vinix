// SPDX-License-Identifier: GPL-2.0-only
@[has_globals]
module idt
import x86.idt.vectorpool
__global (
	fixture_pool vectorpool.Pool
	fixture_dispatcher voidptr
	fixture_allocations_left i32
	fixture_releases_left i32
)
pub fn fixture_reset() {
	fixture_pool = vectorpool.Pool{}
	fixture_dispatcher = unsafe { nil }
	fixture_allocations_left = -1
	fixture_releases_left = -1
}
pub fn fixture_limit_allocations(count i32) { fixture_allocations_left = count }
pub fn fixture_limit_releases(count i32) { fixture_releases_left = count }
pub fn fixture_handler() voidptr { return fixture_dispatcher }
pub fn allocate_managed_vector(handler voidptr) ?vectorpool.Lease {
	if handler == unsafe { nil } || (fixture_dispatcher != unsafe { nil } && fixture_dispatcher != handler) { return none }
	if fixture_allocations_left == 0 { return none }
	lease := fixture_pool.allocate_managed() or { return none }
	if fixture_allocations_left > 0 { fixture_allocations_left-- }
	fixture_dispatcher = handler
	return lease
}
pub fn release_managed_vector(lease vectorpool.Lease, handler voidptr) bool {
	if handler != fixture_dispatcher { return false }
	if fixture_releases_left == 0 { return false }
	if !fixture_pool.release(lease) { return false }
	if fixture_releases_left > 0 { fixture_releases_left-- }
	return true
}

