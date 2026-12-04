/* SPDX-License-Identifier: GPL-2.0-only */
#ifndef VINIX_LINUXKPI_PCI_MMIO_NATIVE_H
#define VINIX_LINUXKPI_PCI_MMIO_NATIVE_H
#include <stdint.h>
/* Prepare the existing non-RAM, below-4-GiB direct mapping with UC/NX.
 * The caller owns a claimed PCI BAR and retains its device. Before publishing
 * or retrying, it must complete a cache flush on every online CPU, including
 * after a NULL result because a partial cache-type transition is possible. */
void *vinix_linuxkpi_pci_mmio_direct(uint64_t, uint64_t);
#endif
