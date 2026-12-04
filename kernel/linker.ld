/* Tell the linker that we want an x86_64 ELF64 output file */
OUTPUT_FORMAT(elf64-x86-64)

/* We want the symbol main__kmain to be our entry point */
ENTRY(main__kmain)

/* Define the program headers we want so the bootloader gives us the right */
/* MMU permissions; this also allows us to exert more control over the linking */
/* process. */
PHDRS
{
    text    PT_LOAD;
    rodata  PT_LOAD;
    data    PT_LOAD;
}

SECTIONS
{
    /* We want to be placed in the topmost 2GiB of the address space, for optimisations */
    /* and because that is what the Limine spec mandates. */
    /* Any address in this region will do, but often 0xffffffff80000000 is chosen as */
    /* that is the beginning of the region. */
    . = 0xffffffff80000000;

    text_start = .;

    .text : {
        *(.text .text.* .init.text .init.text.*)
    } :text

    /* Move to the next memory page for .rodata */
    . = ALIGN(CONSTANT(MAXPAGESIZE));

    text_end = .;
    rodata_start = .;

    .rodata : {
        *(.rodata .rodata.* .init.rodata .init.rodata.*)
        /* Only the unchanged e1000e module initializer runs at network init. */
        . = ALIGN(8);
        __vinix_e1000e_init_start = .;
        KEEP(*e1000e/netdev.o(.initcall6.init))
        __vinix_e1000e_init_end = .;
    } :rodata

    /* Move to the next memory page for .data */
    . = ALIGN(CONSTANT(MAXPAGESIZE));

    rodata_end = .;
    data_start = .;

    .data : {
        /* Linux per-CPU symbols describe a template, copied once per CPU. */
        . = ALIGN(CONSTANT(MAXPAGESIZE));
        __vinix_percpu_start = .;
        KEEP(*(.data..percpu .data..percpu.*))
        __vinix_percpu_end = .;
        *(.data .data.* .init.data .init.data.*)

        /* Place the sections that contain the Limine requests as part of the .data */
        /* output section. */
        KEEP(*(.requests_start_marker))
        KEEP(*(.requests))
        KEEP(*(.requests_end_marker))
    } :data

    /* NOTE: .bss needs to be the last thing mapped to :data, otherwise lots of */
    /* unnecessary zeros will be written to the binary. */
    /* If you need, for example, .init_array and .fini_array, those should be placed */
    /* above this. */
    .bss : {
        *(.bss .bss.*)
        *(COMMON)
    } :data

    data_end = .;

    /* Discard .note.* and .eh_frame* since they may cause issues on some hosts. */
    /DISCARD/ : {
        *(.eh_frame*)
        *(.note .note.*)
    }
}
