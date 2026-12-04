/* SPDX-License-Identifier: GPL-2.0-or-later */
#ifndef VINIX_LINUX_TIME_H
#define VINIX_LINUX_TIME_H
/* Keep Linux's actual 64-bit time types and arithmetic. Userspace copy,
 * timezone, calendar and legacy 32-bit time services have no native bridge. */
#ifdef VINIX_LINUXKPI_HOST_TEST
#pragma push_macro("timeval")
#define timeval vinix_linux_timeval
#endif
#include <linux/time64.h>
/* The compatibility declarations retain Linux's original 32-bit records. */
#include <vdso/time32.h>
/* Original time32.h declaration over the original UAPI return record.
 * An executed legacy timestamp conversion still needs its native owner. */
struct __kernel_old_timeval ns_to_kernel_old_timeval(s64 nsec);
#ifdef VINIX_LINUXKPI_HOST_TEST
#pragma pop_macro("timeval")
#endif
#endif
