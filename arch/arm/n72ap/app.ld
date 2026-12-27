/* Fixed-address, self-contained ARM image. No external symbols or
   loader-selected pointers. The first instruction is always at +32. */
ENTRY(app_main)
SECTIONS {
    .image 0x08012000 : {
        LONG(0x31415042) /* BPA1 */
        LONG(1)          /* panel ABI */
        LONG(ADDR(.image))
        LONG(SIZEOF(.image))
        LONG(app_main)
        LONG(320)        /* words in the shared page slice */
        LONG(app_kind)   /* zero for dashboard, CON1 for Console */
        LONG(0)
        KEEP(*(.text.app_main))
        *(.text* .rodata*)
        . = ALIGN(4);
    }
    ASSERT(app_main == ADDR(.image) + 32, "unexpected app entry")
    ASSERT(SIZEOF(.image) <= 8192, "app exceeds the two-page slot")
    .data : { *(.data* .bss* COMMON) }
    ASSERT(SIZEOF(.data) == 0, "use the supplied page for app state")
    /DISCARD/ : { *(.ARM.exidx* .ARM.extab*) }
}
