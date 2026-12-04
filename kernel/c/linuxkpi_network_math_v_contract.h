/* SPDX-License-Identifier: GPL-2.0-only */
#ifndef VINIX_LINUXKPI_NETWORK_MATH_V_CONTRACT_H
#define VINIX_LINUXKPI_NETWORK_MATH_V_CONTRACT_H
#include "linuxkpi_network_net_v_contract.h"
#define u64 vkh_linux_u64
#define timezone vkh_linux_timezone
#define ffs vkh_linux_ffs
#define fls vkh_linux_fls
#include <linux/crc32.h>
#include <linux/math64.h>
#include <net/ip6_checksum.h>
#include <linux/bug.h>
typedef const unsigned char vne_const_u8;
typedef const struct in6_addr vne_const_in6;
#undef fls
#undef ffs
#undef timezone
#undef u64
_Static_assert(sizeof(struct in6_addr) == 16, "original IPv6 address ABI");
_Static_assert(sizeof(vnd_u64) == 8, "original Linux arithmetic ABI");
#endif
