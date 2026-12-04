/* SPDX-License-Identifier: GPL-2.0-only */
#ifndef VINIX_E1000E_RUNTIME_PROFILE_H
#define VINIX_E1000E_RUNTIME_PROFILE_H
/*
 * The running driver and its V ABI facade must include this same profile.
 * The broad source audit independently inventories PM/PTP-enabled Linux.
 * Initial native support is one linear MTU-1500 port, single MSI and NAPI.
 * Power management, PTP and hardware timestamp service are not advertised.
 */
#if defined(CONFIG_PM) || defined(CONFIG_PM_SLEEP) || \
    defined(CONFIG_PTP_1588_CLOCK) || defined(CONFIG_E1000E_HWTS)
#error "Vinix e1000e runtime PM/PTP services are not implemented"
#endif
#define CONFIG_PCI 1
#define CONFIG_PCI_MSI 1
#define CONFIG_HAS_DMA 1
#define CONFIG_NET 1
#define CONFIG_NETDEVICES 1
#define CONFIG_ETHERNET 1
#define CONFIG_INET 1
#define CONFIG_NET_VENDOR_INTEL 1
#define CONFIG_E1000E 1
#define CONFIG_CRC32 1
#endif
