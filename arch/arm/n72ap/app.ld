/* Fixed-address, self-contained ARM image. No external symbols or
   loader-selected pointers. The first instruction is always at +32. */
ENTRY(app_main)
SECTIONS {
    .image 0x08012000 : {
        LONG(0x31415042) /* BPA1 */
        LONG(2)          /* shared prefix plus private workspace */
        LONG(ADDR(.image))
        LONG(SIZEOF(.image))
        LONG(app_main)
        LONG(user_words)
        LONG(app_kind)   /* registered slot tag */
        LONG(0)
        *(.text.app_arena_trampoline)
        KEEP(*(.text.*_main))
        *(.text* .rodata*)
        . = ALIGN(4);
    }
    ASSERT(app_main == ADDR(.image) + 32, "unexpected app entry")
    ASSERT(SIZEOF(.image) <= app_bytes, "app exceeds the executable window")
    .data : { *(.data* .bss* COMMON) }
    ASSERT(SIZEOF(.data) == 0, "use the supplied page for app state")
    /DISCARD/ : { *(.ARM.exidx* .ARM.extab*) }
}
