// SPDX-License-Identifier: GPL-2.0-only
// Invoked before original driver registration in the native e1000e profile.
// Uses the production ABI and real native allocator, including its OOM hook.
@[translated]
module networkheadercore

#include "linuxkpi_network_memory_v_contract.h"

fn C.vinix_linuxkpi_test_alloc_oom(i32)

fn network_memory_release(pointer voidptr) {
	network_vfree(unsafe { &C.vnm_const_void(pointer) })
}

// Keep the native -no-builtin fixture independent of fixed-array indexing
// runtime helpers while exercising exactly the same six boundary sizes.
fn network_memory_size_selftest(size uint) i32 {
	ordinary := network_vmalloc(size)
	if ordinary == unsafe { nil } { return -4 }
	if uint(ordinary) & (C.PAGE_SIZE - 1) != 0 {
		network_memory_release(ordinary)
		return -5
	}
	unsafe {
		bytes := &u8(ordinary)
		bytes[0] = 0x5a
		bytes[size - 1] = 0xa5
	}
	network_memory_release(ordinary)

	zeroed := network_vzalloc(size)
	if zeroed == unsafe { nil } { return -6 }
	mut valid := uint(zeroed) & (C.PAGE_SIZE - 1) == 0
	unsafe {
		bytes := &u8(zeroed)
		for i := uint(0); i < size; i++ {
			if bytes[i] != 0 { valid = false; break }
		}
	}
	network_memory_release(zeroed)
	if !valid { return -7 }
	return 0
}

@[export: 'vinix_linuxkpi_network_memory_selftest']
pub fn network_memory_selftest() i32 {
	if !C.vinix_linuxkpi_may_sleep() { return -1 }
	defer { C.vinix_linuxkpi_test_alloc_oom(-1) }
	network_memory_release(unsafe { nil })

	// Rejected requests and unsupported page allocation must not consume
	// native backing. The next valid request must observe this exact failure.
	C.vinix_linuxkpi_test_alloc_oom(0)
	if network_vmalloc(0) != unsafe { nil }
		|| network_vzalloc(0) != unsafe { nil }
		|| network_vmalloc(~uint(0)) != unsafe { nil }
		|| network_vzalloc(network_vmalloc_limit + 1) != unsafe { nil }
		|| network_alloc_pages(C.GFP_KERNEL, 0, -1, unsafe { nil }) != unsafe { nil } {
		return -2
	}
	failed := network_vmalloc(1)
	if failed != unsafe { nil } {
		network_memory_release(failed)
		return -3
	}
	// The injected failure is one-shot; normal requests must now work.
	mut result := network_memory_size_selftest(1)
	if result != 0 { return result }
	result = network_memory_size_selftest(33)
	if result != 0 { return result }
	result = network_memory_size_selftest(4095)
	if result != 0 { return result }
	result = network_memory_size_selftest(4096)
	if result != 0 { return result }
	result = network_memory_size_selftest(4097)
	if result != 0 { return result }
	return network_memory_size_selftest(16384)
}
