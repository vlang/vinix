// SPDX-License-Identifier: GPL-2.0-or-later
@[has_globals]
module irqstate

#include <pthread.h>

fn C.pthread_key_create(key &u32, destructor voidptr) i32
fn C.pthread_setspecific(key u32, value voidptr) i32
fn C.pthread_getspecific(key u32) voidptr

// Hosted threads model their own interrupt mask. The native VM separately
// qualifies the architecture's real mask and driver callback context.
__global mask_key u32
__global initialized bool

pub fn initialize() {
	if initialized { return }
	if C.pthread_key_create(&mask_key, unsafe { nil }) != 0 { panic('IRQ fixture TLS allocation') }
	initialized = true
}

pub fn enabled() bool { return C.pthread_getspecific(mask_key) == unsafe { nil } }

pub fn set_enabled(enabled bool) {
	if C.pthread_setspecific(mask_key, voidptr(if enabled { uint(0) } else { uint(1) })) != 0 {
		panic('IRQ fixture TLS update')
	}
}
