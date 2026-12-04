/* SPDX-License-Identifier: GPL-2.0-only */
#ifndef VINIX_LINUXKPI_PCI_NATIVE_H
#define VINIX_LINUXKPI_PCI_NATIVE_H
#include <stdbool.h>
#include <stdint.h>
typedef bool (*vinix_pci_match_fn)(void *, uint32_t, uint32_t, uint32_t);
typedef int32_t (*vinix_pci_probe_fn)(void *, void *, uint64_t, void **);
typedef int32_t (*vinix_pci_remove_fn)(void *, void *);
/* Probe publishes retained ownership before fallible setup; zero means
 * original probe AND network open/attach succeeded. Remove reports zero only
 * after all ownership is safely retired, including on failed probe. */
int32_t vinix_linuxkpi_pci_native_register(void *, void *, void *, void *);
int32_t vinix_linuxkpi_pci_native_unregister(void *);
int32_t vinix_linuxkpi_pci_native_info(uint64_t, uint32_t *, uint32_t *, uint32_t *, uint32_t *);
int32_t vinix_linuxkpi_pci_native_read(uint64_t, uint32_t, uint32_t, uint32_t *);
int32_t vinix_linuxkpi_pci_native_write(uint64_t, uint32_t, uint32_t, uint32_t);
int32_t vinix_linuxkpi_pci_native_command(uint64_t, uint16_t, uint16_t);
bool vinix_linuxkpi_pci_native_may_wait(void);
void vinix_linuxkpi_pci_native_fatal(void);
#endif
