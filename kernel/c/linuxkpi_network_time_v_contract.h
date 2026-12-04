/* SPDX-License-Identifier: GPL-2.0-or-later */
#ifndef VINIX_LINUXKPI_NETWORK_TIME_V_CONTRACT_H
#define VINIX_LINUXKPI_NETWORK_TIME_V_CONTRACT_H
/* Keep the original Linux scalar namespace separate from V's stdint aliases. */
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
#include <linux/ktime.h>
typedef ktime_t vnt_ktime;
typedef enum tk_offsets vnt_offset;
#undef fls
#undef ffs
#undef timezone
#undef u64
#include "stack_slots.h"
#include "linuxkpi_realtime_native.h"
_Static_assert(sizeof(vnt_ktime) == 8 && sizeof(vnt_offset) == 4,
    "Original Linux ktime and offset ABI");
_Static_assert(sizeof(((struct timespec64 *)0)->tv_sec) == 8 &&
    sizeof(((struct timespec64 *)0)->tv_nsec) == 8,
    "Original Linux time64 fields");
_Static_assert(TK_OFFS_REAL == 0 && TK_OFFS_BOOT == 1 && TK_OFFS_TAI == 2,
    "Original Linux clock selectors");
#endif
