/* SPDX-License-Identifier: GPL-2.0-or-later */
#ifndef VINIX_ASM_MSR_H
#define VINIX_ASM_MSR_H
#include <asm/msr-index.h>
#ifndef __ASSEMBLY__
#include <linux/types.h>
#include <uapi/asm/msr.h>
#include <asm/shared/msr.h>
/* Raw, unordered cycle access. */
unsigned long long rdtsc(void);
/* Like original x86 rdmsrl/wrmsrl, these require a valid accessible MSR.
 * The fault-catching variants have separate contracts. */
uint64_t vinix_linuxkpi_read_msr(unsigned int index);
void vinix_linuxkpi_write_msr(unsigned int index, uint64_t value);
#define rdmsrl(index, result) ((result) = vinix_linuxkpi_read_msr(index))
#define wrmsrl(index, value) vinix_linuxkpi_write_msr(index, value)
#endif
#endif
