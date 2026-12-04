/* SPDX-License-Identifier: GPL-2.0-only */
#ifndef VINIX_LINUXKPI_NETWORK_RATELIMIT_NATIVE_H
#define VINIX_LINUXKPI_NETWORK_RATELIMIT_NATIVE_H
#include <stdint.h>
typedef const char vnr_const_char;
int32_t net_ratelimit(void);
/* A distinct C identifier preserves the original const format-pointer type
 * without activating an unrelated V C._printk binding. This declaration
 * names the existing printk assembler symbol; it adds no implementation. */
int vinix_linuxkpi_network_ratelimit_printk(const char *, ...)
    __asm__("_printk");
#endif
