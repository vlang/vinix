/* SPDX-License-Identifier: GPL-2.0-only */
#ifndef VINIX_LINUXKPI_NETWORK_RATELIMIT_NATIVE_H
#define VINIX_LINUXKPI_NETWORK_RATELIMIT_NATIVE_H
#include <stdint.h>
int32_t net_ratelimit(void);
int _printk(const char *, ...);
#endif
