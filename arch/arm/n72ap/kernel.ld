ENTRY(_start)

/* Leave the low page and the loader's stack at 0x08400000 alone. */
MEMORY {
    kernel (rwx) : ORIGIN = 0x08010000, LENGTH = 2M
    display (rw) : ORIGIN = 0x0fc00000, LENGTH = 600K
}

SECTIONS {
    .text : { KEEP(*(.text.boot)) *(.text*) text_end = .; } > kernel
    /* LLD's 64-bit build ID follows the ELF note header and "GNU" name. */
    .note.gnu.build-id : ALIGN(4) { build_id = . + 16; *(.note.gnu.build-id) } > kernel
    ASSERT(SIZEOF(.note.gnu.build-id) == 24, "expected an eight-byte build ID")
    .rodata : { *(.rodata*) } > kernel
    .ARM.exidx : { *(.ARM.exidx*) } > kernel
    .data : { *(.data*) } > kernel
    /* The private FIT replaces this final word with a length, then appends
       calibration words and the firmware stream before the zeroed BSS. */
    .touch : ALIGN(4) { touch_image = .; LONG(0); } > kernel
    .touch_data (NOLOAD) : { . += 1024 + 48612; } > kernel
    .bss (NOLOAD) : ALIGN(4) {
        bss_start = .;
        *(.bss .bss.* COMMON)
        . = ALIGN(4);
        /* Only the capture ID and run count need initialization. */
        snapshot = .;
        . += 8;
        bss_end = .;
        . += LENGTH(display);
        snapshot_words = ABSOLUTE((. - snapshot) / 4);
    } > kernel
    .stack (NOLOAD) : ALIGN(8) {
        . += 4K;
        panic_stack_top = .;
        . += 4K;
        irq_stack_top = .;
        . += 16K;
        stack_top = .;
    } > kernel

    /* The loader owns scanout. Never include its bytes in an ELF load segment. */
    framebuffer = ORIGIN(display);
    frame_bytes = LENGTH(display);
    frame_pixels = frame_bytes / 4;
    ASSERT(frame_pixels == 320 * 480, "N72AP requires a packed 320x480 framebuffer")
}
