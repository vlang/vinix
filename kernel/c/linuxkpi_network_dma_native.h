/* SPDX-License-Identifier: GPL-2.0-only */
/* Scalar boundary: native device ownership is separate from Linux types. */
#ifndef VINIX_LINUXKPI_NETWORK_DMA_NATIVE_H
#define VINIX_LINUXKPI_NETWORK_DMA_NATIVE_H
#include <stdbool.h>
#include <stdint.h>

void *vinix_linuxkpi_network_dma_create(void *native_device, uint64_t generation);
int32_t vinix_linuxkpi_network_dma_masks(void *, uint64_t, uint64_t, uint64_t);
uint64_t vinix_linuxkpi_network_dma_map(void *, uint64_t, void *, uint64_t, int32_t, uint64_t);
int32_t vinix_linuxkpi_network_dma_unmap(void *, uint64_t, uint64_t, uint64_t, int32_t, uint64_t);
int32_t vinix_linuxkpi_network_dma_sync_cpu(void *, uint64_t, uint64_t, uint64_t, int32_t);
int32_t vinix_linuxkpi_network_dma_sync_device(void *, uint64_t, uint64_t, uint64_t, int32_t);
void *vinix_linuxkpi_network_dma_alloc(void *, uint64_t, uint64_t, uint64_t *, uint64_t);
int32_t vinix_linuxkpi_network_dma_free(void *, uint64_t, uint64_t, void *, uint64_t, uint64_t);
int32_t vinix_linuxkpi_network_dma_begin_close(void *, uint64_t);
int32_t vinix_linuxkpi_network_dma_finish_close(void *, uint64_t, bool);
int32_t vinix_linuxkpi_network_dma_destroy(void *, uint64_t);
#endif
