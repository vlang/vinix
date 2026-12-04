// SPDX-License-Identifier: GPL-2.0-only
// Called from the boot thread after native DMA initialization.
module linuxkpi

import lib

#include "linuxkpi_e1000e_native.h"

fn C.vinix_linuxkpi_network_memory_selftest() i32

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
	if !pci_irq_dispatch_native_selftest() {
		lib.kpanic(unsafe { nil }, c'linuxkpi: native PCI MSI dispatch self-test failed')
	}
	// Exercise the production metadata allocator before a driver can own
	// any rings. Repetition plus exact settled page equality detects leaks.
	before := selftest_free_baseline()
	for _ in 0 .. 200 {
		status := C.vinix_linuxkpi_network_memory_selftest()
		if status != 0 {
			C.kprintf(c'linuxkpi: Ethernet metadata allocation self-test failed: %d\n', status)
			return false
		}
	}
	after := selftest_free_baseline()
	if after != before {
		C.kprintf(c'linuxkpi: Ethernet metadata allocation retained pages: before=%llu after=%llu\n', before, after)
		return false
	}
	C.kprintf(c'linuxkpi: Ethernet metadata allocation alignment, zeroing and OOM tests passed; no pages retained\n')
	initialize := unsafe { E1000eInitcall(entry) }
	result := initialize()
	if result != 0 {
		C.kprintf(c'linuxkpi: unchanged e1000e registration failed: %d\n', result)
		return false
	}
	C.kprintf(c'linuxkpi: unchanged e1000e PCI driver registered\n')
	return true
}
