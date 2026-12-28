#include "touch.h"
.syntax unified
.arm
.fpu vfpv2
.equ HISTORY_WORDS, 16 + 256  @ Per-buffer shell state and last Console list
.equ EVENT_WORDS, 2 + 4 * 2   @ FIFO header and four events
.section .text.boot, "ax"
.global _start
.type _start, %function
_start:
    @ Check little-endian SVC and SCTLR.M/C/I before using the stack or RAM.
    mrs r0, cpsr
    and r1, r0, #0x1f
    cmp r1, #0x13
    bne bad_entry
    tst r0, #0x200
    bne bad_entry
    cpsid if
    mrc p15, 0, r0, c1, c0, 0
check_sctlr:
    tst r0, #5
    tsteq r0, #0x1000
    bne bad_entry
    ldr sp, =stack_top
    ldr r0, =bss_start
    ldr r1, =bss_end
    mov r2, #0
1:
    cmp r0, r1
    strlo r2, [r0], #4
    blo 1b

    @ U-Boot must leave CLCD and VIDCON0 enabled, with window 0 packed at (0,0).
    ldr r3, =0x38900000
    ldr r0, [r3]
    add r1, r3, #0x1b00
    ldr r1, [r1, #0x10]
    and r0, r0, r1
    tst r0, #1
    beq bad_display

    .macro require_window offset, value
        ldr r0, [r3, #\offset]
        ldr r1, =\value
        cmp r0, r1
        bne bad_display
    .endm
    require_window 0x20, 0x200700    @ 32-bit XRGB
    require_window 0x24, framebuffer
    require_window 0x28, 320         @ pitch in pixels
    require_window 0x2c, 0           @ origin
    require_window 0x30, 0x014001e0  @ width << 16 | height

    @ No calls or pushes before filling all three descending stacks.
    ldr r0, =panic_guard
    ldr r1, =stack_fill
1:
    str r1, [r0], #4
    cmp r0, sp
    blo 1b
    bl vectors_init

    @ Start with fault descriptors, even on a warm boot.
    ldr r0, =page_tables
    ldr r1, =panic_guard
    mov r2, #0
1:
    str r2, [r0], #4
    cmp r0, r1
    blo 1b
    ldr r0, =page_tables
    ldr r1, =table_words
    ldr r2, =page_layout
    ldr r3, =layout_words
    bl build_pages
    cmp r0, #0
    beq bad_mapping

    @ TTBR0 covers the whole address space. Domain 0 is a client so
    @ AP and XN apply even to privileged accesses.
    mov r1, #0
    mcr p15, 0, r1, c7, c10, 4     @ drain table writes
    mcr p15, 0, r1, c13, c0, 0     @ no FCSE relocation
    mcr p15, 0, r1, c13, c0, 1     @ CONTEXTIDR = 0 (kernel/probe ASID)
    mcr p15, 0, r1, c2, c0, 2      @ TTBCR.N = 0
    ldr r0, =page_tables
    mcr p15, 0, r0, c2, c0, 0
    mov r0, #1
    mcr p15, 0, r0, c3, c0, 0
    mcr p15, 0, r1, c7, c6, 0      @ discard loader data before enabling D-cache
    mcr p15, 0, r1, c7, c5, 0      @ discard loader instructions before enabling I-cache
    mcr p15, 0, r1, c8, c7, 0      @ invalidate unified TLB
    mcr p15, 0, r1, c7, c10, 4
    mrc p15, 0, r0, c1, c0, 0
    bic r0, r0, #(3 << 28)         @ no access flags or TEX remapping
    bic r0, r0, #(1 << 25)         @ little-endian exception entry
    orr r0, r0, #(1 << 23)         @ extended small pages
    orr r0, r0, #0x1000            @ instruction cache
    orr r0, r0, #5                 @ data cache and MMU
write_control:
    mcr p15, 0, r0, c1, c0, 0
    mcr p15, 0, r1, c7, c5, 4      @ flush prefetch buffer
    mrc p15, 0, r0, c1, c0, 0
    tst r0, #1
    tstne r0, #4
    tstne r0, #0x1000
    tstne r0, #(1 << 23)
    beq bad_mapping
    @ Grant CP10/CP11 (VFP11) access, record FPSID, and keep FPEXC.EN clear so
    @ kernel execution stays hardware-enforced integer-only.
    mrc p15, 0, r0, c1, c0, 2
    orr r0, r0, #(0xf << 20)
    mcr p15, 0, r0, c1, c0, 2
    mov r1, #0
    mcr p15, 0, r1, c7, c5, 4      @ ISB before VFP system register access
    vmrs r0, fpsid
    ldr r2, =vfp_id
    str r0, [r2]
    vmsr fpexc, r1
    ldr r0, =phys_pool
    ldr r1, =phys_words
    bl phys_init
    ldr r0, =space_table
    ldr r1, =space_words
    bl space_init
    bl irq_init
    ldr r4, =0x3c7000b4  @ Timer F count, configured by U-Boot
    ldr r8, [r4]
    ldr r0, =last_sample
    str r8, [r0]
    mov r5, #0                 @ Foreground scheduling flags
    ldr r9, =touch_image
    ldr r9, [r9]         @ Zero in the public FIT
    ldr r0, =48612
    cmp r9, r0
    movne r9, #0
    mov r6, #0
    mov r7, #0
    mov r0, #1                 @ First draw uses the loader page
draw:
    cmp r0, #2
    ldreq r10, =backbuffer
    ldrne r10, =framebuffer
    ldreq r11, =back_history
    ldrne r11, =boot_history
    mov r0, #0
    str r0, [r11, #20]         @ Clear page[5] (gpu_drawn) before paint
    ldr r1, =gpu_scene
    ldr r2, [r1]
    cmp r2, #0
    beq try_surface
    ldr r0, =space_table
    ldr r2, =space_words
    push {r0, r2}              @ space_table slice
    ldr r0, =mbx_scratch
    ldr r2, =mbx_work
    push {r0, r2}              @ scratch_phys, work_phys
    mov r0, r11
    mov r2, #HISTORY_WORDS
    push {r0, r2}              @ page history slice
    ldr r2, =gpu_words
    push {r1, r2}              @ gpu_scene slice
    mov r0, r10                @ frame_phys
    mov r1, r7                 @ controls
    ldr r2, =deck_state
    ldr r3, =DECK_WORDS
    bl gpu_frame
    add sp, sp, #32
    str r0, [r11, #20]         @ page[5] = 1 if MBX rendered this frame
    cmp r0, #0
    bne do_paint
try_surface:
    ldr r1, =surface_state
    ldr r2, [r1]
    cmp r2, #0
    beq do_paint
    mov r2, #4
    push {r1, r2}              @ surface_state slice
    ldr r0, =space_table
    ldr r1, =space_words
    push {r0, r1}              @ space_table slice
    mov r0, r10                @ frame_phys
    mov r1, r7                 @ controls
    ldr r2, =deck_state
    ldr r3, =DECK_WORDS
    bl surface_frame
    add sp, sp, #16
    str r0, [r11, #20]         @ page[5] = 1 if Arena surface blitted this frame
do_paint:
    ldr r0, =touch_state
    ldr r1, =diagnostics
    ldr r2, =DIAG_WORDS
    ldr r3, =uptime_seconds
    ldr r3, [r3]
    mov r12, #10
    push {r1-r3}               @ Diagnostics and uptime
    push {r0, r12}             @ Touch state
    mov r12, #HISTORY_WORDS
    push {r8, r11, r12}        @ Timer sample and per-page history
    mov r0, r10
    ldr r1, =frame_pixels
    mov r2, r6
    mov r3, r7
    ldr r11, [r4]
    bl paint
    add sp, sp, #32
    cmp r0, #1
    beq finish
    mcr p15, 0, r0, c7, c10, 4
    ldr r2, [r4]
    sub r2, r2, r11
    push {r0, r1}              @ Paint kind and alignment padding
    ldr r0, =display_state
    ldr r1, =DISPLAY_WORDS
    mov r3, r10
    bl display_present
    add sp, sp, #8
poll_timer:
    ldr r8, [r4]
    tst r5, #4                 @ Don't start SPI before its deadline
    bne poll_usb
    cmp r9, #0
    blne touch_poll
poll_usb:
    bl usb_poll
    cmp r0, #1
    beq restart
    ldr r0, =audio_state
    ldr r1, [r0]
    cmp r1, #0
    beq poll_power
    ldr r10, =audio_ring
    mov r11, #0
    push {r10, r11}            @ ring_phys + alignment pad
    mov r11, #512
    push {r10, r11}            @ audio_ring slice
    ldr r10, =audio_stream
    mov r11, #16
    push {r10, r11}            @ audio_stream slice
    ldr r10, =transfer_banks
    ldr r11, =backlight_state
    ldr r12, =LIGHT_WORDS
    push {r10-r12, lr}         @ Bank base, shared I2C timing and link base
    ldr r10, =audio_links
    str r10, [sp, #12]         @ Physical address of the identity-mapped links
    ldr r11, =LINK_WORDS
    push {r10, r11}
    ldr r1, =AUDIO_WORDS
    ldr r2, =transfer_state
    mov r3, #9
    bl audio_poll
    add sp, sp, #48
poll_power:
    ldr r0, =battery_state
    ldr r1, =BATTERY_WORDS
    ldr r2, [r4]
    ldr r3, =display_state
    ldr r3, [r3, #48]           @ Panel phase interlocks backlight enable
    ldr r10, =deck_state
    ldr r11, =DECK_WORDS
    push {r2, r3, r10, r11}
    ldr r2, =backlight_state
    ldr r3, =LIGHT_WORDS
    bl power_poll
    add sp, sp, #16
    @ A compare latched during paint or device polling belongs to this
    @ turn. Drain it before dispatch, while no app slice is active.
    ldr r0, =timer_stats
    ldr r0, [r0]
    cmp r0, #1
    bleq irq_window
    ldr r8, [r4]
    ldr r1, =STATE_WORDS
    ldr r2, =event_queue
    mov r3, #EVENT_WORDS
    ldr r10, =backlight_state
    ldr r11, =LIGHT_WORDS
    ldr r12, =audio_state
    ldr r0, =AUDIO_WORDS
    push {r0, lr}              @ Audio length and alignment padding
    ldr r0, =event_state
    push {r10-r12}             @ Backlight slice and audio state
    ldr r10, =remote_input
    ldr r11, =REMOTE_WORDS
    push {r8, r10, r11}        @ Timer F and USB input slice
    ldr r10, =touch_state
    mov r11, #TOUCH_WORDS
    push {r10, r11}
    bl event_turn
    add sp, sp, #40
    mov r5, r0
    tst r5, #2
    bne restart
    ldr r10, =space_table
    ldr r11, =space_words
    push {r10, r11}
    ldr r10, =audio_stream
    mov r11, #16
    push {r10, r11}
    ldr r10, =audio_state
    ldr r11, =AUDIO_WORDS
    push {r10, r11}
    ldr r10, =diagnostics
    ldr r2, =deck_state
    sub r11, r2, r10
    lsr r11, r11, #2
    push {r10, r11}
    ldr r0, =event_state
    ldr r1, =STATE_WORDS
    ldr r2, =deck_state
    ldr r3, =DECK_WORDS
    bl audio_stream_check
    add sp, sp, #32
    orr r5, r5, r0
    ldr r10, =active_space
    mov r11, #8
    push {r10, r11}
    ldr r10, =page_layout
    ldr r11, =layout_words
    push {r10, r11}
    ldr r10, =phys_pool
    ldr r11, =phys_words
    push {r10, r11}
    ldr r10, =space_table
    ldr r11, =space_words
    push {r10, r11}
    ldr r10, =diagnostics
    ldr r2, =deck_state
    sub r11, r2, r10
    lsr r11, r11, #2           @ Read-only prefix excludes mutable Deck state
    push {r10, r11}
    ldr r10, =app_overrides
    ldr r11, =override_words
    push {r10, r11}
    ldr r10, =app_bundle
    ldr r11, =bundle_words
    push {r10, r11}
    and r0, r5, #1
    ldr r12, =user_report
    ldr r12, [r12]
    push {r0, r12}             @ Dirty flag and probe state
    ldr r12, =timer_stats
    ldr r12, [r12]
    push {r8, r12}             @ now and timer mode
    ldr r0, =event_state
    ldr r1, =STATE_WORDS
    ldr r2, =deck_state
    ldr r3, =DECK_WORDS
    bl app_turn
    add sp, sp, #72
    and r1, r0, #1
    orr r5, r5, r1
    lsrs r6, r0, #1
    beq after_app
    cmp r6, #1
    bne run_app_slice
    ldr r10, =active_space
    ldr r11, [r10, #16]        @ arena_base
    ldr r12, [r10, #20]        @ arena_bytes
    push {r8, r11, r12, lr}    @ now, arena_base, arena_bytes, pad
    ldr r0, =diagnostics
    ldr r2, =deck_state
    sub r1, r2, r0
    lsr r1, r1, #2
    push {r0, r1}              @ log prefix
    ldr r0, =touch_state
    mov r1, #TOUCH_WORDS
    push {r0, r1}              @ touch slice
    ldr r0, =deck_state
    ldr r1, =DECK_WORDS
    push {r0, r1}              @ deck state
    ldr r0, [r10, #8]          @ app data_phys
    ldr r1, =user_words
    ldr r2, =event_state
    ldr r3, =STATE_WORDS
    bl app_snapshot
    add sp, sp, #40
    ldr r10, =active_space
    ldr r0, =gpu_scene
    ldr r1, =gpu_words
    push {r0, r1}
    ldr r0, [r10, #8]          @ app data_phys
    ldr r1, [r10, #12]         @ abi_words
    ldr r2, =deck_state
    ldr r3, =DECK_WORDS
    bl gpu_snapshot
    add sp, sp, #8
    ldr r10, =active_space
    ldr r0, =audio_stream
    mov r1, #16
    push {r0, r1}
    ldr r0, [r10, #8]          @ app data_phys
    ldr r1, [r10, #12]         @ abi_words
    ldr r2, =deck_state
    ldr r3, =DECK_WORDS
    bl audio_stream_snapshot
    add sp, sp, #8
run_app_slice:
    ldr r10, =active_space
    mov r0, r6                 @ 1=fresh, 2=resume
    ldr r1, [r10, #12]         @ abi_words
    ldr r2, [r10, #0]          @ l1_phys
    ldr r3, [r10, #4]          @ asid
    bl app_slice
    ldr r10, =surface_state
    mov r11, #4
    push {r10, r11, r12}       @ surface_state + alignment pad
    ldr r10, =gpu_scene
    ldr r11, =gpu_words
    push {r10, r11}
    ldr r10, =phys_pool
    ldr r11, =phys_words
    push {r10, r11}
    ldr r10, =space_table
    ldr r11, =space_words
    push {r10, r11}
    ldr r10, =backlight_state
    ldr r11, =LIGHT_WORDS
    push {r10, r11}
    ldr r10, =app_overrides
    ldr r11, =override_words
    push {r10, r11}
    ldr r12, =active_space
    ldr r10, [r12, #24]        @ code_phys
    ldr r11, [r12, #28]        @ code_words
    push {r10, r11}
    ldr r10, =event_state
    ldr r11, =STATE_WORDS
    push {r0, r10, r11}        @ result + state slice
    ldr r2, [r12, #8]          @ data_phys
    ldr r3, [r12, #12]         @ abi_words
    ldr r0, =deck_state
    ldr r1, =DECK_WORDS
    bl app_result
    add sp, sp, #72
    tst r0, #2
    orrne r5, r5, #8           @ Compute continuation: skip WFI idle, service I/O and resume
    and r1, r0, #1
    orr r5, r5, r1
    cmp r1, #0
    beq after_app
    ldr r10, =audio_ring
    mov r11, #512
    push {r10, r11}
    ldr r10, =audio_stream
    mov r11, #16
    push {r10, r11}
    ldr r10, =audio_state
    ldr r11, =AUDIO_WORDS
    push {r10, r11}
    ldr r12, =active_space
    ldr r0, [r12, #8]          @ data_phys
    ldr r1, [r12, #12]         @ abi_words
    ldr r2, =deck_state
    ldr r3, =DECK_WORDS
    bl audio_stream_submit
    add sp, sp, #24
after_app:
    @ Run a bounded background ASID audio refill slice when a resident USE_AUDIO
    @ app opted into background streaming and the PL080 ring flipped halves.
    ldr r10, =audio_stream
    ldr r0, [r10, #44]         @ ST_BG
    cmp r0, #0
    beq after_bg_audio
    ldr r0, [r10, #24]         @ ST_NEED
    cmp r0, #0
    beq after_bg_audio
    push {r8, r12}             @ now + alignment pad
    ldr r0, =bg_space
    mov r1, #4
    push {r0, r1}
    ldr r0, =space_table
    ldr r1, =space_words
    push {r0, r1}
    mov r0, r10
    mov r1, #16
    push {r0, r1}              @ audio_stream slice
    ldr r0, =audio_state
    ldr r1, =AUDIO_WORDS
    push {r0, r1}
    ldr r0, =diagnostics
    ldr r2, =deck_state
    sub r1, r2, r0
    lsr r1, r1, #2
    push {r0, r1}
    ldr r0, =event_state
    ldr r1, =STATE_WORDS
    ldr r2, =deck_state
    ldr r3, =DECK_WORDS
    bl audio_bg_prepare
    add sp, sp, #48
    cmp r0, #0
    beq after_bg_audio
    mov r6, #1                 @ 1 = fresh, 2 = resume across a 1 ms tick edge
    mov r7, #0                 @ Bounded to at most 4 ticks (~3-4 ms)
bg_slice_loop:
    ldr r10, =bg_space
    mov r0, r6
    ldr r1, [r10, #12]         @ abi_words
    ldr r2, [r10, #0]          @ l1_phys
    ldr r3, [r10, #4]          @ asid
    bl app_slice
    cmp r0, #0
    bne bg_slice_done
    add r7, r7, #1
    cmp r7, #4
    movlo r6, #2
    blo bg_slice_loop
bg_slice_done:
    push {r0, r12}             @ result + alignment pad
    ldr r10, =audio_ring
    mov r11, #512
    push {r10, r11}
    ldr r10, =audio_stream
    mov r11, #16
    push {r10, r11}
    ldr r10, =audio_state
    ldr r11, =AUDIO_WORDS
    push {r10, r11}
    ldr r12, =bg_space
    ldr r0, [r12, #8]          @ data_phys
    ldr r1, [r12, #12]         @ abi_words
    ldr r2, =deck_state
    ldr r3, =DECK_WORDS
    bl audio_bg_finish
    add sp, sp, #32
after_bg_audio:
    bl files_turn
    orr r5, r5, r0
redraw:
    ldr r0, =console_state
    ldm r0, {r6, r7}
    ldr r0, =remote_input
    str r7, [r0, #16]          @ Logical screen, even while waiting for scanout
    ldr r0, =backlight_state
    ldr r1, =LIGHT_WORDS
    ldr r2, =panel_saved
    ldr r3, =PANEL_WORDS
    push {r0-r3}
    ldr r0, =display_state
    ldr r1, =DISPLAY_WORDS
    mov r2, r8
    mov r3, r5
    bl display_poll
    add sp, sp, #16
    cmp r0, #0
    bne draw

idle:
    tst r5, #8                 @ A touch deadline just expired
    bne poll_timer
    tst r5, #4
    cmpeq r9, #2               @ Back-to-back transfers skip idle
    beq poll_timer
    ldr r0, =diagnostics
    ldr r1, =DIAG_WORDS
    mov r2, r8
    mov r3, r5
    bl idle_prepare
    cmp r0, #0
    beq check_user
    ldr r0, =timer_stats
    mov r1, #4
    bl timer_probe
check_user:
    ldr r0, =user_report
    ldr r0, [r0]
    cmp r0, #1
    beq run_user
    bl irq_idle
    b poll_timer

run_user:
    bl user_slice
    cmp r0, #0
    orrne r5, r5, #1
    bne redraw
    b poll_timer

restart:
    bl silence_audio
    ldr r0, =deck_state
    ldr r1, =DECK_WORDS
    bl motion_stop
    ldr r1, =0x3c800000  @ WDTCON, same reset request as N72 U-Boot
    mov r0, #0x100000
    str r0, [r1]
    mov r0, #4
    b finish

bad_entry:
    b bad_entry
bad_mapping:
    mov r0, #6
    b finish
bad_display:
    mov r0, #3
    b finish

.global finish
finish:
    ldr r1, =boot_status
    str r0, [r1]
    @ Drain the ARM1176 write buffer before parking the CPU.
    mov r2, #0
    mcr p15, 0, r2, c7, c10, 4
.global halt
halt:
    b halt

@ Stop the speaker before a watchdog reset or fatal fault.
.global silence_audio
silence_audio:
    ldr r0, =audio_state
    ldr r1, [r0]
    cmp r1, #0
    bxeq lr
    ldr r1, =AUDIO_WORDS
    b audio_abort

.section .dma, "aw", %nobits
.balign 16
.equ LINK_WORDS, 33 * 4
audio_links:
    .space LINK_WORDS * 4
.section .bss, "aw", %nobits
.equ PANEL_WORDS, 48 + 3 * 256  @ Controller registers and RGB lookup tables
panel_saved:
    .space PANEL_WORDS * 4
.balign 4
boot_history:
    .space HISTORY_WORDS * 4
back_history:
    .space HISTORY_WORDS * 4
.global boot_status
boot_status:
    .space 4
.global vfp_id
vfp_id:
    .space 4
.global event_state, STATE_WORDS
event_state:
    .space 16              @ Button debounce
console_state:
    .space 8               @ Phase and display word
    .space 8               @ Power press time and input capture
last_sample:
    .space 4
.global uptime_seconds
uptime_seconds:
    .space 4
    .space 4                   @ Fractional microseconds
    .space 16                  @ Marker and touch deadlines, two words each
    .space 4                   @ Published RAM app mask
    .space 4                   @ Foreground input grants
.equ STATE_WORDS, (. - event_state) / 4
.global event_queue, EVENT_WORDS
event_queue:
    .space EVENT_WORDS * 4

.section .text.__aeabi_memcpy4, "ax"
.global __aeabi_memcpy4, __aeabi_memcpy8
.type __aeabi_memcpy8, %function
.type __aeabi_memcpy4, %function
__aeabi_memcpy8:
__aeabi_memcpy4:
1:
    cmp r2, #4
    blo 2f
    ldr r3, [r1], #4
    str r3, [r0], #4
    sub r2, r2, #4
    b 1b
2:
    cmp r2, #0
    bxeq lr
    ldrb r3, [r1], #1
    strb r3, [r0], #1
    subs r2, r2, #1
    bne 2b
    bx lr

.section .text.delay, "ax"
.global delay_us
@ Timer F subtraction also works across wrap. Bound spins if the clock stops.
delay_us:
    ldr r1, =0x3c7000b4
    ldr r2, [r1]
    mov r12, r0, lsl #8
1:
    ldr r3, [r1]
    sub r3, r3, r2
    cmp r3, r0
    bxhs lr
    subs r12, r12, #1
    bne 1b
    bx lr

@ The latest complete page is also the screenshot and panic destination.
.global submitted_frame
submitted_frame:
    ldr r0, =display_state
    ldr r0, [r0, #32]
    cmp r0, #1
    ldreq r0, =backbuffer
    ldrne r0, =framebuffer
    bx lr

@ Opaque to the optimizer. Each call performs exactly one register access.
.section .text.mmio, "ax"
.global n72_drain
.type n72_drain, %function
n72_drain:
    mov r0, #0
    mcr p15, 0, r0, c7, c10, 4
    bx lr
.size n72_drain, . - n72_drain

.global n72_read32
.type n72_read32, %function
n72_read32:
    ldr r0, [r0]
    bx lr
.size n72_read32, . - n72_read32

.global n72_write32
.type n72_write32, %function
n72_write32:
    str r1, [r0]
    bx lr
.size n72_write32, . - n72_write32
