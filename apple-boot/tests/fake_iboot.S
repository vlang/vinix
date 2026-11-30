// Copyright (c) 2026 Alexander Medvednikov. All rights reserved.
// Use of this source code is governed by a GPL v2 license
// that can be found in the LICENSE file.

/* SPDX-License-Identifier: GPL-2.0-or-later */
/* What iBoot does last before starting a custom kernel, for the QEMU test:
 * EL2 with HCR_EL2.E2H set (Apple cores fix it at 1), the MMU off, x0 at the
 * boot arguments, a jump to the image's entry point. The harness fills in the
 * two words at the end. */
.section .text
.globl _start
_start:
    mrs x0, hcr_el2
    orr x0, x0, #(1 << 34) // E2H
    orr x0, x0, #(1 << 31) // RW
    msr hcr_el2, x0
    isb
    // The EL2 virtual timer (PPI 28) as a Group 0 interrupt, which a GICv3 with
    // one security state signals as an FIQ. Level-sensitive and never
    // acknowledged, so the line follows the timer, as on Apple silicon: the
    // kernel takes its timer through the handler it takes it through there.
    movz x2, #0x0800, lsl #16 // GICD: enable Group 0, affinity routing
    mov w3, #0x11
    str w3, [x2]
    movz x2, #0x080a, lsl #16 // GICR: wake
    ldr w3, [x2, #0x14]
    bic w3, w3, #2
    str w3, [x2, #0x14]
1:  ldr w3, [x2, #0x14]
    tbnz w3, #2, 1b
    add x2, x2, #0x10, lsl #12 // its SGIs and PPIs: Group 0, PPI 28 enabled
    str wzr, [x2, #0x80]
    mov w3, #0x80
    strb w3, [x2, #0x41c]
    mov w3, #(1 << 28)
    str w3, [x2, #0x100]
    mrs x3, S3_4_C12_C9_5 // ICC_SRE_EL2
    orr x3, x3, #0xf
    msr S3_4_C12_C9_5, x3
    isb
    mov x3, #7
    msr S3_0_C12_C12_5, x3 // ICC_SRE_EL1
    isb
    mov x3, #0xff
    msr S3_0_C4_C6_0, x3 // ICC_PMR_EL1
    mov x3, #1
    msr S3_0_C12_C12_6, x3 // ICC_IGRPEN0_EL1
    isb
    ldr x0, boot_args
    ldr x1, entry
    br x1

.align 3
boot_args:
    .quad 0
entry:
    .quad 0
