// SPDX-License-Identifier: GPL-2.0-only
// Called from the boot thread after native DMA initialization.
module linuxkpi

#include "linuxkpi_e1000e_native.h"

@[c_extern]
__global C.__vinix_e1000e_init_start u8
@[c_extern]
__global C.__vinix_e1000e_init_end u8

type E1000eInitcall = fn () i32

pub fn e1000e_initialise() bool {
	if !may_sleep() { return false }
	start := unsafe { uint(&C.__vinix_e1000e_init_start) }
	end := unsafe { uint(&C.__vinix_e1000e_init_end) }
	// The linker retains just netdev.o's original built-in initializer.
	// An absent or ambiguous initializer must never silently enable a NIC.
	if end < start || end - start != sizeof(voidptr) {
		C.kprintf(c'linuxkpi: e1000e initializer inventory is invalid\n')
		return false
	}
	entry := unsafe { *&voidptr(start) }
	if entry == unsafe { nil } { return false }
	initialize := unsafe { E1000eInitcall(entry) }
	result := initialize()
	if result != 0 {
		C.kprintf(c'linuxkpi: unchanged e1000e registration failed: %d\n', result)
		return false
	}
	C.kprintf(c'linuxkpi: unchanged e1000e PCI driver registered\n')
	return true
}
