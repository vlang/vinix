/* SPDX-License-Identifier: GPL-2.0-only */
#ifndef VINIX_LINUXKPI_NETWORK_MEMORY_V_CONTRACT_H
#define VINIX_LINUXKPI_NETWORK_MEMORY_V_CONTRACT_H
#include "linuxkpi_network_net_v_contract.h"
#define u64 vkh_linux_u64
#define timezone vkh_linux_timezone
#define ffs vkh_linux_ffs
#define fls vkh_linux_fls
#include <linux/mm.h>
#include <linux/vmalloc.h>
#include <vinix/runtime.h>
typedef const void vnm_const_void;
typedef const struct page vnm_const_page;
#undef fls
#undef ffs
#undef timezone
#undef u64
_Static_assert(PAGE_SIZE == 4096 && sizeof(unsigned long) == 8,
               "native x86 Ethernet allocation geometry");
_Static_assert(sizeof(gfp_t) == 4 && sizeof(unsigned int) == 4 &&
               sizeof(int) == 4, "original page allocator scalar ABI");
int32_t vinix_linuxkpi_network_memory_selftest(void);
#endif
