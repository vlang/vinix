/* SPDX-License-Identifier: GPL-2.0-or-later */
#ifndef VINIX_ASM_LOCAL_H
#define VINIX_ASM_LOCAL_H
/* The native atomic boundary does not import x86 atomic implementation
 * headers. Restore the genuine dependency used by Linux's local counters. */
#include <asm/rmwcc.h>
#include_next <asm/local.h>
#endif
