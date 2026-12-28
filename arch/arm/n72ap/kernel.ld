ENTRY(_start)

/* Leave the low page and the loader's stack at 0x08400000 alone. */
MEMORY {
    kernel (rwx) : ORIGIN = 0x08010000, LENGTH = 3M
    display (rw) : ORIGIN = 0x0fc00000, LENGTH = 600K
}

SECTIONS {
    .text : {
        KEEP(*(.text.boot))
        . = ALIGN(4K);
        user_text = .;
        KEEP(*(.user .text.user_main))
        ASSERT(. <= user_text + 4K, "user program exceeds one page")
        . = user_text + 4K;
        app_slot = .;
        app_main = . + 32;
        . = app_slot + 8K;
        app_staging = .;
        . += 8K;
        *(.text*)
        text_end = .;
        . = ALIGN(4K);
    } > kernel
    ASSERT(user_main >= user_text && user_main < user_text + 4K, "user entry outside user text")
    ASSERT(app_slot == 0x08012000, "app address must match app.ld")
    /* LLD's 64-bit build ID follows the ELF note header and "GNU" name. */
    .note.gnu.build-id : ALIGN(4) { ro_start = .; build_id = . + 16; *(.note.gnu.build-id) } > kernel
    ASSERT(SIZEOF(.note.gnu.build-id) == 24, "expected an eight-byte build ID")
    .rodata : {
        *(.rodata*)
        . = ALIGN(4);
        app_bundle = .;
        KEEP(*(.bundle))
        bundle_words = ABSOLUTE((. - app_bundle) / 4);
        /* Only the private FIT builder fills the controller read program. */
        . = ALIGN(64);
        nand_read_seq = .;
        . += 4184;
        nand_read_words = ABSOLUTE((. - nand_read_seq) / 4);
        . = ALIGN(4);
        /* memory_report copies the byte counts, then scans between the
           private stack boundaries. RAM and low page follow n72ap.dts. */
        memory_layout = .;
        LONG(128M)
        LONG(LENGTH(kernel))
        LONG(LENGTH(display))
        LONG(4K)
        LONG(touch_image + 4 - _start)
        LONG(bss_start - (touch_image + 4))
        LONG(panic_guard - bss_start)
        LONG(guard_bytes)
        LONG(panic_guard)
        LONG(panic_stack_top)
        LONG(irq_stack_top)
        LONG(stack_top)
        LONG(stack_fill)
        memory_words = ABSOLUTE((. - memory_layout) / 4);
        /* Page-aligned boundaries for the identity map. */
        page_layout = .;
        LONG(_start)
        LONG(ro_start)
        LONG(bss_start)
        LONG(page_tables)
        LONG(panic_guard)
        LONG(irq_guard)
        LONG(svc_guard)
        LONG(stack_top)
        LONG(ORIGIN(display))
        LONG(ORIGIN(display) + LENGTH(display))
        LONG(user_text)
        LONG(user_data)
        LONG(alt_tables)
        layout_words = ABSOLUTE((. - page_layout) / 4);
    } > kernel
    .ARM.exidx : { *(.ARM.exidx*) } > kernel
    .data : { *(.data*) } > kernel
    ASSERT(SIZEOF(.data) == 0, "initialized writable data needs its own pages")
    /* The private FIT replaces this final word with a length, then appends
       calibration words and the firmware stream before the zeroed BSS. */
    .touch : ALIGN(4) { touch_image = .; LONG(0); } > kernel
    .touch_data (NOLOAD) : { . += 1024 + 48612; } > kernel
    .bss (NOLOAD) : ALIGN(4K) {
        bss_start = .;
        *(.bss .bss.* COMMON)
        . = ALIGN(4);
        /* Clear metadata only. The lengths bound access to the NOLOAD buffers. */
        /* Zero magic means use the bundled image until a successful upload. */
        app_overrides = .;
        override_words = ABSOLUTE(bundle_words + 2 * 2048);
        . += override_words * 4;
        transfer_state = .;
        . += 9 * 4;
        snapshot = .;
        . += 8;
        bss_end = .;
        . += LENGTH(display);
        /* A triangle replaces the current screenshot. Keep the first
           4098 words for its capture and align the GPU workspace. */
        mbx_scene = ALIGN(snapshot + 8 + 16K, 4K);
        /* The largest benchmark uses a 320x128 destination, one
           guard page, a packed 128x128 sprite and a CPU reference. */
        mbx_sprite = mbx_scene + 8K + 160K + 4K;
        mbx_cpu = mbx_sprite + 64K;
        ASSERT(mbx_cpu + 160K <= ., "MBX workspace exceeds snapshot")
        snapshot_words = ABSOLUTE((. - snapshot) / 4);
        transfer_banks = .;
        . += 2 * 256K;
        transfer_words = ABSOLUTE((. - transfer_banks) / 4);
        /* Render a complete frame before the controller can scan this page. */
        . = ALIGN(4K);
        backbuffer = .;
        . += LENGTH(display);
        /* Private MBX page tables and two offscreen test pages. */
        mbx_scratch = .;
        ASSERT((mbx_scratch & 0xfff) == 0, "MBX tables require page alignment")
        . += 16K;
        /* Private user data and descending stack end at the table boundary. */
        . = ALIGN(. + 4K, 16K) - 4K;
        user_data = .;
        . += 4K;
        user_stack_top = .;
        /* One 16 KiB first-level table and up to 24 coarse tables. */
        page_tables = .;
        . += 40K;
        table_words = ABSOLUTE((. - page_tables) / 4);
        . = ALIGN(16K);
        alt_tables = .;
        . += table_words * 4;
    } > kernel
    stack_fill = 0xa5a5a5a5;
    guard_bytes = 4K;
    .stack (NOLOAD) : ALIGN(4K) {
        panic_guard = .;
        . += guard_bytes;
        . += 4K;
        panic_stack_top = .;
        irq_guard = .;
        . += guard_bytes;
        . += 4K;
        irq_stack_top = .;
        svc_guard = .;
        . += guard_bytes;
        . += 16K;
        stack_top = .;
    } > kernel

    /* The loader owns scanout. Never include its bytes in an ELF load segment. */
    framebuffer = ORIGIN(display);
    frame_bytes = LENGTH(display);
    frame_pixels = frame_bytes / 4;
    ASSERT(frame_pixels == 320 * 480, "N72AP requires a packed 320x480 framebuffer")
}
