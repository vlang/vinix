/* SPDX-License-Identifier: GPL-2.0-only */
/* Preserve genuine Linux DMA types and declarations. Linear skb allocations
 * belong to the native kernel, so map_single must not manufacture a Linux
 * struct page or assume Linux's direct-map virtual addresses. */
#ifndef VINIX_LINUX_DMA_MAPPING_H
#define VINIX_LINUX_DMA_MAPPING_H
#ifdef CONFIG_HAS_DMA
#define dma_map_single_attrs vinix_linux_original_dma_map_single_attrs
#include_next <linux/dma-mapping.h>
#undef dma_map_single_attrs
dma_addr_t dma_map_single_attrs(struct device *dev, void *ptr, size_t size,
                               enum dma_data_direction dir, unsigned long attrs);
#else
#include_next <linux/dma-mapping.h>
#endif
#endif
