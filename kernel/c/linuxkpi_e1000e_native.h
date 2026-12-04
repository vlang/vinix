/* SPDX-License-Identifier: GPL-2.0-only */
#ifndef VINIX_LINUXKPI_E1000E_NATIVE_H
#define VINIX_LINUXKPI_E1000E_NATIVE_H
/* Linker-defined bounds around the one unchanged e1000e initcall pointer. */
extern unsigned char __vinix_e1000e_init_start;
extern unsigned char __vinix_e1000e_init_end;
int vinix_linuxkpi_network_memory_selftest(void);
#endif
