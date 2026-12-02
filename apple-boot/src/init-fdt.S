/* SPDX-License-Identifier: GPL-2.0-or-later */
.text
.global _start
_start:
    bl vinix_fdt_init
    brk #0
.section .note.GNU-stack,"",%progbits
