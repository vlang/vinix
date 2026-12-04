/* SPDX-License-Identifier: GPL-2.0-only */
#ifndef VINIX_LINUXKPI_NETWORK_DMA_V_CONTRACT_H
#define VINIX_LINUXKPI_NETWORK_DMA_V_CONTRACT_H
/* Share the existing V/Linux header namespace convention. Linux u64 remains
 * its original unsigned-long-long type; the V backend's u64 is kept separate.
 * These aliases preserve the authentic public declarations and record layout. */
#undef va_arg
#undef atomic_fetch_add
#undef atomic_fetch_sub
#undef atomic_fetch_and
#undef atomic_fetch_or
#undef atomic_fetch_xor
#undef atomic_exchange
#undef atomic_compare_exchange_strong
#undef atomic_compare_exchange_weak
#define u64 vkh_linux_u64
#define timezone vkh_linux_timezone
#define ffs vkh_linux_ffs
#define fls vkh_linux_fls
#include <linux/device.h>
#include <linux/dma-mapping.h>
#include <linux/gfp.h>
#include <linux/spinlock.h>
typedef dma_addr_t vnd_dma_addr;
typedef u64 vnd_u64;
typedef enum dma_data_direction vnd_direction;
#undef fls
#undef ffs
#undef timezone
#undef u64
#include "linuxkpi_network_dma_native.h"
#include "stack_slots.h"
#include "linuxkpi_v_primitives.h"
_Static_assert(sizeof(vnd_dma_addr) == 8, "DMA address width");
_Static_assert(sizeof(vnd_u64) == 8, "Linux mask width");
_Static_assert(sizeof(vnd_direction) == 4, "Linux DMA direction width");
_Static_assert(sizeof(size_t) == 8 && sizeof(unsigned long) == 8, "x86 DMA word ABI");
int vinix_linuxkpi_dma_attach(struct device *, void *native_owner, uint64_t generation);
int vinix_linuxkpi_dma_begin_close(struct device *);
int vinix_linuxkpi_dma_finish_close(struct device *, bool hardware_quiesced);
int vinix_linuxkpi_dma_quarantine(struct device *);
#endif
