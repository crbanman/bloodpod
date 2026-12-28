ENTRY(_start)
INCLUDE build/apps.ld
app_words = app_bytes / 4;

/* Leave the low page and the loader's stack at 0x08400000 alone. */
MEMORY {
    kernel (rwx) : ORIGIN = 0x08010000, LENGTH = 3M
    /* Beyond the 16 MiB DFU target and below the 0x0b000000 loader. */
    work (rw) : ORIGIN = 0x0a000000, LENGTH = 8M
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
        . = app_slot + app_bytes;
        *(.text*)
        text_end = .;
        . = ALIGN(4K);
    } > kernel
    ASSERT(user_main >= user_text && user_main < user_text + 4K, "user entry outside user text")
    ASSERT(app_slot == 0x08012000, "app address must match app.ld")
    ASSERT(app_slot + app_bytes <= 0x08100000, "app window must fit in one coarse table")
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
        LONG(LENGTH(kernel) + LENGTH(work))
        LONG(LENGTH(display))
        LONG(4K)
        LONG(touch_image + 4 - _start)
        LONG(image_end - (touch_image + 4))
        LONG(panic_guard - bss_start)
        LONG(guard_bytes)
        LONG(panic_guard)
        LONG(panic_stack_top)
        LONG(irq_stack_top)
        LONG(stack_top)
        LONG(stack_fill)
        LONG(dma_start - bss_start)
        LONG(user_data - dma_start)
        LONG(vfp_id)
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
        LONG(image_end)
        LONG(user_guard)
        LONG(user_stack)
        LONG(dma_start)
        layout_words = ABSOLUTE((. - page_layout) / 4);
    } > kernel
    .ARM.exidx : { *(.ARM.exidx*) } > kernel
    .data : { *(.data*) } > kernel
    ASSERT(SIZEOF(.data) == 0, "initialized writable data needs its own pages")
    /* The private FIT replaces this final word with a length, then appends
       calibration words and the firmware stream before the zeroed BSS. */
    .touch : ALIGN(4) { touch_image = .; LONG(0); } > kernel
    .touch_data (NOLOAD) : { . += 1024 + 48612; . = ALIGN(4K); image_end = .; } > kernel
    .bss (NOLOAD) : ALIGN(4K) {
        bss_start = .;
        *(.bss .bss.* COMMON)
        . = ALIGN(4);
        phys_pool = .;
        . += 892 * 4;
        phys_words = ABSOLUTE((. - phys_pool) / 4);
        space_table = .;
        . += 128 * 4;
        space_words = ABSOLUTE((. - space_table) / 4);
        active_space = .;
        . += 8 * 4;
        gpu_scene = .;
        . += 3088 * 4;
        gpu_words = ABSOLUTE((. - gpu_scene) / 4);
        surface_state = .;
        . += 4 * 4;
        audio_stream = .;
        . += 16 * 4;
        bg_space = .;
        . += 4 * 4;
        arena_upload = .;
        . += 12 * 4;
        /* Clear metadata only. The lengths bound access to the NOLOAD buffers. */
        /* Zero magic means use the bundled image until a successful upload. */
        app_overrides = .;
        . += override_words * 4;
        transfer_state = .;
        . += 9 * 4;
        /* Separate uncached DMA/GPU/scanout buffers from cacheable kernel BSS. */
        . = ALIGN(4K);
        dma_start = .;
        *(.dma .dma.*)
        . = ALIGN(4);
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
        /* Uncached MBX Lite per-app 3D workspace (80K params, 12K regions, 36K lists). */
        mbx_work = .;
        ASSERT((mbx_work & 0xfff) == 0, "MBX work buffer requires page alignment")
        . += 128K;
        /* Uncached 2 x 256-frame stereo 16-bit PCM circular DMA ring. */
        . = ALIGN(16);
        audio_ring = .;
        . += 512 * 4;
        /* Put table alignment padding before user memory, keeping it
           privileged. The guard separates workspace and descending stack. */
        . = ALIGN(. + user_words * 4 + 4K, 16K) - user_words * 4 - 4K;
        user_data = .;
        . += user_words * 4;
        user_guard = .;
        . += 4K;
        user_stack = .;
        . += 16K;
        user_stack_top = .;
        user_stack_words = ABSOLUTE((. - user_stack) / 4);
        /* One 16 KiB first-level table and up to 32 coarse tables. */
        . = ALIGN(16K);
        page_tables = .;
        . += 48K;
        table_words = ABSOLUTE((. - page_tables) / 4);
    } > work
    ASSERT(user_stack_top == page_tables, "user stack mapping includes uncleared padding")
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
    } > work

    /* The loader owns scanout. Never include its bytes in an ELF load segment. */
    framebuffer = ORIGIN(display);
    frame_bytes = LENGTH(display);
    frame_pixels = frame_bytes / 4;
    ASSERT(frame_pixels == 320 * 480, "N72AP requires a packed 320x480 framebuffer")
}
