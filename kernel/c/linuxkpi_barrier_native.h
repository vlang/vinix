/* SPDX-License-Identifier: GPL-2.0-only */
#ifndef VINIX_LINUXKPI_BARRIER_NATIVE_H
#define VINIX_LINUXKPI_BARRIER_NATIVE_H
/* Native V implementations; no allocation, sleeping, or interrupt changes.
 * These order CPU/device accesses. They do not flush posted PCI writes or
 * replace DMA mapping/cache ownership operations. */
void vinix_linuxkpi_mb(void);
void vinix_linuxkpi_rmb(void);
void vinix_linuxkpi_wmb(void);
void vinix_linuxkpi_dma_mb(void);
void vinix_linuxkpi_dma_rmb(void);
void vinix_linuxkpi_dma_wmb(void);
#endif
