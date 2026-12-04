/* SPDX-License-Identifier: GPL-2.0-only */
#ifndef VINIX_LINUXKPI_NETWORK_MMIO_V_CONTRACT_H
#define VINIX_LINUXKPI_NETWORK_MMIO_V_CONTRACT_H
#include "linuxkpi_pci_v_contract.h"
#define u64 vkh_linux_u64
#define timezone vkh_linux_timezone
#define ffs vkh_linux_ffs
#define fls vkh_linux_fls
#include <linux/io.h>
#include <linux/smp.h>
#include <asm/special_insns.h>
typedef volatile void vnp_mmio_volatile_void;
#undef fls
#undef ffs
#undef timezone
#undef u64
#include "linuxkpi_pci_mmio_native.h"
/* Existing native SMP queue readiness, immutable after successful setup. */
bool vks_smp_ready(void);
#endif
