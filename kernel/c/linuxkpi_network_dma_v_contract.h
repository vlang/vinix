/* SPDX-License-Identifier: GPL-2.0-only */
#ifndef VINIX_LINUXKPI_NETWORK_DMA_V_CONTRACT_H
#define VINIX_LINUXKPI_NETWORK_DMA_V_CONTRACT_H
#include <linux/device.h>
#include <linux/dma-mapping.h>
#include <linux/gfp.h>
#include <linux/spinlock.h>
#include "linuxkpi_network_dma_native.h"
typedef dma_addr_t vnd_dma_addr;
typedef u64 vnd_u64;
typedef enum dma_data_direction vnd_direction;
_Static_assert(sizeof(vnd_dma_addr) == 8, "DMA address width");
_Static_assert(sizeof(vnd_u64) == 8, "Linux mask width");
_Static_assert(sizeof(vnd_direction) == 4, "Linux DMA direction width");
_Static_assert(sizeof(size_t) == 8 && sizeof(unsigned long) == 8, "x86 DMA word ABI");
int vinix_linuxkpi_dma_attach(struct device *, void *native_owner, uint64_t generation);
int vinix_linuxkpi_dma_begin_close(struct device *);
int vinix_linuxkpi_dma_finish_close(struct device *, bool hardware_quiesced);
#endif
