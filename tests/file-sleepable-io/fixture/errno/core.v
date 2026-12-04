// SPDX-License-Identifier: GPL-2.0-or-later
@[has_globals]
module errno

#include <pthread.h>

fn C.pthread_key_create(key &u32, destructor voidptr) i32
fn C.pthread_setspecific(key u32, value voidptr) i32
fn C.pthread_getspecific(key u32) voidptr

pub const enomem = u64(12)
pub const ebusy = u64(16)
pub const edeadlk = u64(35)
pub const eio = u64(5)

__global error_key u32
__global initialized bool

pub fn initialize() {
	if initialized { return }
	if C.pthread_key_create(&error_key, unsafe { nil }) != 0 {
		panic('errno fixture TLS allocation')
	}
	initialized = true
}

pub fn set(value u64) {
	if C.pthread_setspecific(error_key, voidptr(value)) != 0 { panic('errno fixture TLS update') }
}

pub fn get() u64 { return u64(C.pthread_getspecific(error_key)) }
