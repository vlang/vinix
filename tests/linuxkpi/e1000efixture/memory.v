// SPDX-License-Identifier: GPL-2.0-only
// The freestanding PID 1 needs memory helpers emitted by the C backend.
// There is no libc or V allocator in this guest. Compile with -ffreestanding.
@[translated]
module e1000efixture

#include "linuxkpi_e1000e_guest_abi.h"

@[typedef]
struct C.vinix_e1000e_guest_const_ptr {}

@[export: 'memmove']
pub fn guest_memmove(destination voidptr, source C.vinix_e1000e_guest_const_ptr, length uint) voidptr {
	unsafe {
		output := &u8(destination)
		input := &u8(source)
		if output == input || length == 0 { return destination }
		if uint(output) < uint(input) || uint(output) - uint(input) >= length {
			for i := uint(0); i < length; i++ { output[i] = input[i] }
		} else {
			mut i := length
			for i != 0 { i--; output[i] = input[i] }
		}
		return destination
	}
}

@[export: 'memcpy']
pub fn guest_memcpy(destination voidptr, source C.vinix_e1000e_guest_const_ptr, length uint) voidptr {
	return guest_memmove(destination, source, length)
}

@[export: 'memset']
pub fn guest_memset(destination voidptr, value i32, length uint) voidptr {
	unsafe {
		output := &u8(destination)
		for i := uint(0); i < length; i++ { output[i] = u8(value) }
		return destination
	}
}
