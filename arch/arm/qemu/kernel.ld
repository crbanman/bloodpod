ENTRY(_start)

MEMORY {
    ram (rwx) : ORIGIN = 0, LENGTH = 4M
}

SECTIONS {
    .text 0x10000 : { KEEP(*(.text.boot)) *(.text*) } > ram
    .rodata : { *(.rodata*) } > ram
    .ARM.exidx : { *(.ARM.exidx*) } > ram
    .data : { *(.data*) } > ram
    .bss (NOLOAD) : { *(.bss*) } > ram
    .stack (NOLOAD) : {
        KEEP(*(.stack))
        stack_top = .;
    } > ram
    .frame 0x100000 (NOLOAD) : {
        framebuffer = .;
        . += 320 * 480 * 4;
    } > ram
    frame_bytes = SIZEOF(.frame);
    frame_pixels = frame_bytes / 4;
}
