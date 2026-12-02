/* SPDX-License-Identifier: GPL-2.0-or-later */
/* Linux arm64 Image entry. The packer fills image_size after appending data. */
.section .image_header, "ax"
.global arm64_image_header
arm64_image_header:
    b _start
    .long 0
    .quad 0                   // text_offset
    .quad 0                   // image_size
    .quad 0xa                 // little-endian, 4 KiB, any aligned RAM base
    .quad 0, 0, 0
    .ascii "ARM\x64"
    .long 0

.section .init, "ax"
.align 11
vectors:
.rept 16
    .align 7
    b halt_forever
.endr

.global _start
_start:
    msr daifset, #0xf
    msr spsel, #1
    mov x19, x0               // live flattened device tree
    adr x20, arm64_image_header
    adr x1, vectors
    msr vbar_el1, x1
    mrs x2, CurrentEL
    cmp x2, #8
    b.ne at_el1

    msr vbar_el2, x1
    mov x3, #(1 << 31)        // AArch64 EL1, no stage 2 or IRQ routing
    msr hcr_el2, x3
    isb
    mrs x3, midr_el1
    msr vpidr_el2, x3
    mrs x3, mpidr_el1
    msr vmpidr_el2, x3
    mov x3, #0x0800
    movk x3, #0x30d0, lsl #16
    msr sctlr_el1, x3
    msr cptr_el2, xzr
    msr hstr_el2, xzr
    mov x3, #3
    msr cnthctl_el2, x3
    msr cntvoff_el2, xzr
    msr vttbr_el2, xzr
    mrs x3, icc_sre_el2
    orr x3, x3, #1
    orr x3, x3, #8
    msr icc_sre_el2, x3
    adr x3, at_el1
    msr elr_el2, x3
    mov x3, #0x3c5            // EL1h, exceptions masked
    msr spsr_el2, x3
    isb
    eret

at_el1:
    msr vbar_el1, x1
    adrp x1, loader_stack_top
    add x1, x1, :lo12:loader_stack_top
    mov sp, x1
    isb

    adrp x1, loader_rela_start
    add x1, x1, :lo12:loader_rela_start
    adrp x2, loader_rela_end
    add x2, x2, :lo12:loader_rela_end
1:
    cmp x1, x2
    b.hs 2f
    ldp x3, x4, [x1], #16
    ldr x5, [x1], #8
    cmp w4, #1027             // R_AARCH64_RELATIVE
    b.ne halt_forever
    add x5, x5, x20
    str x5, [x20, x3]
    b 1b
2:
    mov x0, x19
    mov x1, x20
    bl fdt_loader_main
    b halt_forever

.section .stack, "aw", %progbits
.align 4
    .space 0x20000
loader_stack_top:

.text
.global enter_fdt_kernel
enter_fdt_kernel:
    // EL1 entry, already running from the TTBR0 identity range.
    msr mair_el1, x3
    msr tcr_el1, x4
    msr ttbr0_el1, x5
    msr ttbr1_el1, x6
    dsb sy
    isb
    tlbi vmalle1
    ic iallu
    dsb sy
    isb
    msr sctlr_el1, x2
    isb
    msr spsel, #0             // Limine enters the kernel on SP_EL0
    isb
    mov sp, x1
    mov x8, x0
    mov x0, xzr
    mov x1, xzr
    mov x2, xzr
    mov x3, xzr
    br x8

.global halt_forever
halt_forever:
    msr daifset, #0xf
1:
    wfe
    b 1b

.global read_id_aa64mmfr0
read_id_aa64mmfr0:
    mrs x0, id_aa64mmfr0_el1
    ret

.global apple_mmio_write32
apple_mmio_write32:
    str w1, [x0]
    ret

.global fdt_mmio_read32
fdt_mmio_read32:
    ldr w0, [x0]
    ret

.global fdt_store_barrier
fdt_store_barrier:
    dsb sy
    ret
