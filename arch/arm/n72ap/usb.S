.syntax unified
.arm

.equ OTG, 0x38400000
.global DIAG_WORDS
.global REMOTE_WORDS
.equ REMOTE_WORDS, 5
.global BATTERY_WORDS
.equ BATTERY_WORDS, 16
.global LIGHT_WORDS
.equ LIGHT_WORDS, 10
.equ IDLE_WORDS, 12
.global DISPLAY_WORDS
.equ DISPLAY_WORDS, 16
.global AUDIO_WORDS
.equ AUDIO_WORDS, 18
.global DECK_WORDS
.equ DECK_WORDS, 416
.equ FILE_WORDS, 2688          @ Browser, six data forks and one 4 KiB file block
.equ DIAG_WORDS, 20 + 64 * 12 + 7 + REMOTE_WORDS + BATTERY_WORDS + LIGHT_WORDS + IDLE_WORDS + DISPLAY_WORDS + AUDIO_WORDS + FILE_WORDS + DECK_WORDS

.section .dma, "aw", %nobits
.balign 64
usb_rx:
    .space 64
usb_tx:
    .space 64
usb_bulk_rx:
    .space 32768         @ Up to 64 high-speed bulk OUT packets (32 KiB DMA burst)
.balign 64
usb_bulk_tx:
    .space 4096          @ Up to 8 high-speed bulk IN packets (4 KiB DMA burst)
.balign 64
nand_buffers:
    .space 2 * (64 + 4096)     @ Independent descriptors, metadata and data
.equ NAND_WORDS, (. - nand_buffers) / 4

.section .bss, "aw", %nobits
.balign 4
map_state:
    .space (64 + 2 * 384) * 4  @ Cursor, GPT summary and two VSVFL pools
.equ MAP_WORDS, (. - map_state) / 4
file_map:
    .space MAP_WORDS * 4
.equ EXT_WORDS, 3152
file_ext:
    .space EXT_WORDS * 4
browser_file:
    .space 6 * 4
file_result:
    .space 64
usb_state:
    .space 4             @ 0 cold, 1 listening, 2 restart status IN, -1 unavailable
usb_bulk_armed:
    .space 4             @ Byte count armed in DOEPTSIZ2 for current EP2 OUT transfer
.global diagnostics
diagnostics:
    .space 16 * 4
.global timer_stats
timer_stats:
    .space 4 * 4
    .space 64 * 12 * 4
.global user_report
user_report:
    .space 7 * 4
.global remote_input
remote_input:
    .space REMOTE_WORDS * 4
.global battery_state
battery_state:
    .space BATTERY_WORDS * 4
.global backlight_state
backlight_state:
    .space LIGHT_WORDS * 4
.global idle_stats
idle_stats:
    .space IDLE_WORDS * 4
.global display_state
display_state:
    .space DISPLAY_WORDS * 4
.global audio_state
audio_state:
    .space AUDIO_WORDS * 4
file_state:
    .space FILE_WORDS * 4
.global deck_state
deck_state:
    .space DECK_WORDS * 4
.balign 64
ram_disk:
    .space 1072 * 4 + 768 * 1024   @ Directory, page owners and 192 data blocks
.equ DISK_WORDS, (. - ram_disk) / 4

.section .text.usb, "ax"
.global files_turn
.type files_turn, %function
files_turn:
    push {r4, lr}
    ldr r2, =transfer_banks
    ldr r3, =transfer_words
    push {r2, r3}
    ldr r2, =transfer_state
    mov r3, #9
    push {r2, r3}
    ldr r2, =space_table
    ldr r3, =space_words
    push {r2, r3}
    ldr r2, =deck_state
    ldr r3, =DECK_WORDS
    push {r2, r3}
    ldr r2, =file_ext
    ldr r3, =EXT_WORDS
    push {r2, r3}
    ldr r2, =browser_file
    mov r3, #6
    push {r2, r3}
    ldr r2, =ram_disk
    ldr r3, =DISK_WORDS
    push {r2, r3}
    ldr r2, =file_state
    ldr r3, =FILE_WORDS
    push {r2, r3}
    ldr r2, =file_result
    mov r3, #16
    push {r2, r3}
    ldr r2, =file_map
    ldr r3, =MAP_WORDS
    push {r2, r3}
    ldr r2, =nand_buffers
    ldr r3, =nand_read_seq
    push {r2, r3}              @ Physical addresses
    ldr r4, =nand_read_words
    push {r3, r4}
    ldr r3, =NAND_WORDS
    push {r2, r3}
    ldr r2, =diagnostics
    ldr r0, =event_state
    ldr r1, =STATE_WORDS
    ldr r3, =(DIAG_WORDS - FILE_WORDS - DECK_WORDS)
    bl files_poll
    add sp, sp, #104
    cmp r0, #2
    bne files_turn_done
    @ Launch the verified .app package just staged from NAND.
    ldr r0, =page_layout
    ldr r1, =layout_words
    push {r0, r1}
    ldr r0, =phys_pool
    ldr r1, =phys_words
    push {r0, r1}
    ldr r0, =space_table
    ldr r1, =space_words
    push {r0, r1}
    ldr r0, =transfer_state
    ldr r0, [r0, #4]           @ Published ID
    ldr r1, =0x3c7000b4        @ Timer F
    ldr r1, [r1]
    push {r0, r1}
    ldr r0, =event_state
    ldr r1, =STATE_WORDS
    push {r0, r1}
    ldr r0, =diagnostics
    ldr r1, =DIAG_WORDS
    push {r0, r1}
    ldr r2, =transfer_banks
    ldr r3, =transfer_words
    ldr r0, =transfer_state
    mov r1, #9
    bl load_app
    add sp, sp, #48
    mov r0, #1
files_turn_done:
    pop {r4, pc}

.global usb_poll
.type usb_poll, %function
@ Polled DWC2 device. EP0 and EP2 OUT use fixed uncached DMA buffers.
usb_poll:
    push {r4-r8, lr}
    ldr r4, =OTG
    ldr r5, =usb_state
    ldr r6, [r5]
    cmp r6, #0
    beq usb_start
    bmi usb_idle
    ldr r7, [r4, #0x14]        @ GINTSTS
    tst r7, #0x1000
    bne bus_reset
    tst r7, #0x2000
    beq check_out
    mov r0, #0x2000
    str r0, [r4, #0x14]
    mov r0, #0x100             @ release global nonperiodic IN NAK
    str r0, [r4, #0x804]
    ldr r0, [r4, #0x808]       @ DSTS enumerated speed
    and r0, r0, #6
    ldr r1, =diagnostics
    str r0, [r1, #56]          @ Header word 14, zero at high speed
check_out:
    tst r7, #0x80000
    beq check_in
    @ Drain a completed upload packet before any simultaneous EP0
    @ progress query or commit. The host can issue both back to back.
    ldr r0, [r4, #0x818]       @ DAINT
    tst r0, #0x40000
    blne bulk_complete
    ldr r0, [r4, #0xb08]       @ DOEPINT0
    str r0, [r4, #0xb08]
    tst r0, #8
    bne setup_received
    tst r0, #5
    bne listen
check_in:
    tst r7, #0x40000
    beq usb_idle
    ldr r0, [r4, #0x818]       @ DAINT
    tst r0, #2
    beq check_in0
    ldr r1, [r4, #0x928]       @ DIEPINT1
    str r1, [r4, #0x928]
check_in0:
    ldr r0, [r4, #0x908]       @ DIEPINT0
    str r0, [r4, #0x908]
    tst r0, #12                @ AHB error or timeout cancels a pending reset
    bne listen
    tst r0, #1
    beq usb_idle
    cmp r6, #2
    bne listen
    mov r0, #1                 @ status stage completed, use existing watchdog
    pop {r4-r8, pc}
usb_idle:
    mov r0, #0
    pop {r4-r8, pc}

setup_received:
    mov r0, #1
    str r0, [r5]
    ldr r0, [r4, #0x908]
    str r0, [r4, #0x908]       @ do not reuse an earlier IN completion
    ldr r6, =usb_rx
    ldm r6, {r6, r7}
    push {r6-r8, r12}          @ Request, params, timer, padding
    bl submitted_frame
    ldr r1, =frame_pixels
    ldr r2, =snapshot
    ldr r3, =snapshot_words
    push {r0-r3}               @ Read-only display and private capture buffer
    ldr r0, =diagnostics
    ldr r1, =DIAG_WORDS
    ldr r2, =usb_tx
    mov r3, #16
    bl usb_setup
    add sp, sp, #32
    cmn r0, #1
    beq reject_request
    cmp r0, #0xe0000
    beq report_arena_upload
    ldr r1, =0xe0001
    cmp r0, r1
    beq abort_arena_upload
    cmp r0, #0xd0000
    beq report_audio_stream
    cmp r0, #0xc0000
    beq bulk_in_arm
    cmp r0, #0xb0000
    beq report_spaces
    and r1, r0, #0xff0000
    cmp r1, #0xa0000
    beq evict_space
    cmp r0, #0x90000
    beq probe_mbx
    cmp r0, #0x80000
    beq panel_status
    cmp r0, #0x70000
    beq launch_app
    cmp r0, #0x60000
    beq storage
    cmp r0, #0x50000
    beq benchmark
    cmp r0, #0x40000
    beq transfer_control
    ldr r1, =0x10900           @ SET_CONFIGURATION 1
    cmp r6, r1
    moveq r0, #1
    beq bulk_config
    ldr r1, =0x0b01            @ SET_INTERFACE 0
    cmp r6, r1
    moveq r0, #1
    beq bulk_config
    cmp r6, #0x900             @ SET_CONFIGURATION 0
    beq bulk_config
    cmp r0, #0x30000
    bne check_restart
    ldr r0, =phys_pool
    ldr r1, =phys_words
    uxth r2, r7
    push {r0-r2, r12}
    ldr r0, =usb_tx
    mov r1, #16
    ldr r2, =memory_layout
    ldr r3, =memory_words
    bl memory_report
    add sp, sp, #16
    b transmit
probe_mbx:
    ldr r0, =mbx_cpu
    ldr r1, =40960
    ldr r2, =mbx_sprite
    mov r3, #16384
    push {r0-r3, r12}
    ldr r0, =snapshot
    ldr r1, =4098
    uxth r2, r7                @ Validated fixed probe index
    push {r0-r2}
    ldr r0, =usb_tx
    mov r1, #16
    ldr r2, =mbx_scratch
    ldr r3, =mbx_scene
    bl mbx_report
    add sp, sp, #32
    b transmit
storage:
    ldr r0, =map_state
    ldr r1, =MAP_WORDS
    push {r0, r1}
    ldr r2, =nand_buffers
    ldr r3, =NAND_WORDS
    ldr r0, =nand_read_seq
    ldr r1, =nand_read_words
    push {r6, r7}              @ SETUP words
    mov r12, r0
    push {r2, r12}             @ Physical buffer and sequencer addresses
    push {r0, r1}              @ Read-only sequencer slice
    ldr r0, =usb_tx
    mov r1, #16
    bl storage_report
    add sp, sp, #32
    b transmit
panel_status:
    ldr r0, =usb_tx
    mov r1, #16
    ldr r2, =display_state
    ldr r3, =DISPLAY_WORDS
    bl panel_report
    b transmit
benchmark:
    ldr r0, =snapshot
    mov r1, #0
    str r1, [r0, #4]           @ Benchmark invalidates the current screenshot
    add r0, r0, #8
    ldr r1, =frame_pixels
    uxth r2, r7
    push {r0-r3}
    bl submitted_frame
    mov r2, r0
    ldr r0, =usb_tx
    mov r1, #16
    ldr r3, =frame_pixels
    bl display_bench
    add sp, sp, #16
    b transmit
report_audio_stream:
    ldr r0, =audio_stream
    mov r1, #16
    ldr r2, =usb_tx
    mov r3, #16
    bl audio_stream_report
    b transmit
report_arena_upload:
    ldr r0, =arena_upload
    mov r1, #12
    ldr r2, =usb_tx
    mov r3, #16
    bl arena_upload_report
    b transmit
abort_arena_upload:
    ldr r0, =arena_upload
    mov r1, #12
    bl arena_upload_abort
    ldr r0, [r4, #0xb40]
    tst r0, #0x80000000
    movne r0, #0x48000000
    moveq r0, #0x08000000
    str r0, [r4, #0xb40]
    mvn r0, #0
    str r0, [r4, #0xb48]
    mov r2, #0
    bl bulk_arm
    mov r0, #0
    b transmit
report_spaces:
    and r0, r7, #1             @ index 2 -> page 0 (slots 0..6), index 3 -> page 1 (slots 7..8)
    push {r0, r12}
    ldr r0, =space_table
    ldr r1, =space_words
    ldr r2, =usb_tx
    mov r3, #16
    bl space_report
    add sp, sp, #8
    b transmit
evict_space:
    uxth r0, r0
    push {r0, r12}
    ldr r0, =space_table
    ldr r1, =space_words
    ldr r2, =phys_pool
    ldr r3, =phys_words
    bl space_evict
    add sp, sp, #8
    mov r0, #0
    b transmit
launch_app:
    ldr r0, =page_layout
    ldr r1, =layout_words
    push {r0, r1}
    ldr r0, =phys_pool
    ldr r1, =phys_words
    push {r0, r1}
    ldr r0, =space_table
    ldr r1, =space_words
    push {r0, r1}
    lsr r0, r6, #16
    push {r0, r8}             @ Publication ID and current timer
    ldr r0, =event_state
    ldr r1, =STATE_WORDS
    push {r0, r1}
    ldr r0, =diagnostics
    ldr r1, =DIAG_WORDS
    push {r0, r1}
    ldr r2, =transfer_banks
    ldr r3, =transfer_words
    ldr r0, =transfer_state
    mov r1, #9
    bl load_app
    add sp, sp, #48
    cmp r0, #0
    beq reject_request
    mov r0, #0
    b transmit
bulk_in_arm:
    ldr r0, [r4, #0x920]       @ DIEPCTL1
    tst r0, #0x80000000        @ Refuse while an earlier EP1 IN DMA is active
    bne reject_request
    push {r6, r7}              @ request, params
    ldr r0, =usb_bulk_tx
    mov r1, #1024
    push {r0, r1}              @ bulk_tx slice
    ldr r0, =snapshot
    ldr r1, =snapshot_words
    push {r0, r1}              @ shot slice
    ldr r0, =transfer_state
    mov r1, #9
    ldr r2, =transfer_banks
    ldr r3, =transfer_words
    bl bulk_in_stage
    add sp, sp, #24
    cmp r0, #0
    beq reject_request
    mcr p15, 0, r1, c7, c10, 4
    ldr r1, =diagnostics
    ldr r1, [r1, #56]          @ 0 = high speed, non-zero = full speed
    sub r2, r0, #1
    cmp r1, #0
    moveq r1, #512
    lsreq r2, r2, #9
    movne r1, #64
    lsrne r2, r2, #6
    add r2, r2, #1
    orr r2, r0, r2, lsl #19    @ DIEPTSIZ1: PktCnt | XferSize
    str r2, [r4, #0x930]
    ldr r3, =usb_bulk_tx
    str r3, [r4, #0x934]       @ DIEPDMA1
    mvn r2, #0
    str r2, [r4, #0x928]       @ Clear stale DIEPINT1 flags
    ldr r2, =0x84488000        @ EPENA | CNAK | TxFNum=1 | bulk | USBACTEP
    orr r2, r2, r1
    str r2, [r4, #0x920]       @ DIEPCTL1
    mov r0, #0
    b transmit

transfer_control:
    ldr r0, =usb_tx
    mov r1, #16
    mov r2, r6
    mov r3, r7
    bl transfer_call
    b transmit

@ ACK of a bulk packet means the controller received it. Blood validates
@ the contents before advancing progress. An invalid packet leaves it alone.
bulk_complete:
    push {r6, lr}
    ldr r0, [r4, #0xb48]       @ DOEPINT2
    str r0, [r4, #0xb48]
    tst r0, #5
    beq bulk_done
    ldr r1, =diagnostics
    ldr r2, [r1]
    cmp r2, #1
    bne bulk_done
    str r8, [r1, #60]          @ Timer F of last bulk activity
    tst r0, #4                 @ Discard a DMA error
    bne bulk_again
    ldr r0, =usb_bulk_armed
    ldr r0, [r0]
    ldr r1, [r4, #0xb50]       @ DOEPTSIZ2 residual (19-bit XferSize)
    bic r1, r1, #0xff000000
    bic r1, r1, #0x00f80000
    sub r6, r0, r1
    ldr r0, =usb_bulk_rx
    mov r1, #8192              @ Full 32 KiB bulk DMA buffer in words
    push {r0, r6}              @ src_phys, received bytes
    push {r0, r1}              @ packet slice
    ldr r0, =arena_upload
    mov r1, #12
    ldr r2, =space_table
    ldr r3, =space_words
    bl arena_upload_rx
    add sp, sp, #16
    cmp r0, #0
    bne bulk_again
    mov r3, r6                 @ Actual byte count for normal usb_transfer
    mov r1, #1024              @ 4 KiB bulk DMA buffer in words
    mov r2, #0                 @ Internal bulk dispatch
    ldr r0, =usb_bulk_rx
    bl transfer_call
bulk_again:
    mov r2, #0                 @ Preserve DATA0/DATA1 on rearm
    bl bulk_arm
bulk_done:
    pop {r6, pc}

transfer_call:
    push {r4, lr}
    sub sp, sp, #24            @ Private six-word file handle
    mov r4, sp
    mov r12, #6
    push {r4, r12}
    ldr r4, =ram_disk
    ldr r12, =DISK_WORDS
    push {r4, r12}
    push {r0-r3}               @ Packet slice, request and params
    ldr r2, =transfer_banks
    ldr r3, =transfer_words
    ldr r0, =transfer_state
    mov r1, #9
    bl usb_files
    add sp, sp, #56
    pop {r4, pc}

bulk_config:
    mov r6, r0
    bl bulk_stop
    cmp r6, #0
    beq bulk_config_done
    mov r2, #0x10000000        @ Reset data toggle on configuration
    bl bulk_arm
    bl bulk_in_init
bulk_config_done:
    mov r0, #0
    b transmit

bulk_stop:
    ldr r0, [r4, #0xb40]
    tst r0, #0x80000000
    movne r0, #0x48000000      @ EPDIS | SNAK
    moveq r0, #0x08000000
    str r0, [r4, #0xb40]
    mvn r0, #0
    str r0, [r4, #0xb48]
    ldr r0, [r4, #0x920]
    tst r0, #0x80000000
    movne r0, #0x48000000      @ EPDIS | SNAK
    moveq r0, #0x08000000
    str r0, [r4, #0x920]
    mvn r0, #0
    str r0, [r4, #0x928]
    bx lr

bulk_in_init:
    ldr r0, =diagnostics
    ldr r0, [r0, #56]
    cmp r0, #0
    moveq r0, #512
    movne r0, #64
    ldr r1, =0x18488000        @ SETD0PID | SNAK | TxFNum=1 | bulk | USBACTEP
    orr r0, r0, r1
    str r0, [r4, #0x920]
    bx lr

bulk_arm:
    push {r5, r6, lr}
    mov r5, r2
    ldr r0, =diagnostics
    ldr r6, [r0, #56]
    ldr r0, =arena_upload
    mov r1, #12
    mov r2, r6
    bl arena_upload_arm_bytes
    cmp r0, #0
    bne 1f
    cmp r6, #0
    moveq r0, #4096
    movne r0, #64
1:
    ldr r1, =usb_bulk_armed
    str r0, [r1]
    sub r2, r0, #1
    cmp r6, #0
    moveq r1, #512
    lsreq r2, r2, #9
    movne r1, #64
    lsrne r2, r2, #6
    add r2, r2, #1
    orr r2, r0, r2, lsl #19    @ DOEPTSIZ2: PktCnt | XferSize
    ldr r3, =usb_bulk_rx
    str r3, [r4, #0xb54]
    str r2, [r4, #0xb50]
    ldr r2, =0x84088000        @ EPENA | CNAK | bulk | USBACTEP
    orr r1, r1, r2
    orr r1, r1, r5
    str r1, [r4, #0xb40]
    pop {r5, r6, pc}

check_restart:
    cmp r0, #0x20000
    moveq r1, #2
    streq r1, [r5]
    moveq r0, #0
    tst r0, #0x10000
    beq transmit
    and r0, r0, #127
    mov r1, #0x40000
    orr r1, r1, r0, lsl #4
    str r1, [r4, #0x800]       @ DCFG address before the status stage
    mov r0, #0
transmit:
    cmp r0, #64
    bhi reject_request
    orr r0, r0, #0x80000
    str r0, [r4, #0x910]       @ DIEPTSIZ0, one packet
    ldr r1, =usb_tx
    str r1, [r4, #0x914]
    mcr p15, 0, r0, c7, c10, 4
    ldr r1, =0x84008000
    str r1, [r4, #0x900]       @ EPENA | CNAK | USBACTEP, 64 bytes
    b usb_idle
reject_request:
    mov r0, #0x200000
    str r0, [r4, #0x900]
    b listen

bus_reset:
    bl bulk_stop
    mov r0, #0x1000
    str r0, [r4, #0x14]
    ldr r1, =diagnostics
    mov r0, #0
    str r0, [r1]               @ forget configuration, preserve log
    ldr r1, =deck_state
    str r0, [r1]               @ invalidate the desktop session
    ldr r1, =arena_upload
    str r0, [r1]               @ cancel any in-flight direct arena stream
    ldr r1, =remote_input
    mov r2, #0x200             @ ABANDON any pending or held USB input
    str r2, [r1]
    ldr r1, =snapshot
    str r0, [r1, #4]           @ invalidate runs, preserve capture ID
    mov r0, #0x40000
    str r0, [r4, #0x800]
    mvn r0, #0
    str r0, [r4, #0x908]
    str r0, [r4, #0xb08]
    mov r0, #0x8000
    str r0, [r4, #0x900]
listen:
    mov r0, #1
    str r0, [r5]
    ldr r0, =0x20080008        @ one SETUP or OUT status packet
    str r0, [r4, #0xb10]
    ldr r0, =usb_rx
    str r0, [r4, #0xb14]
    ldr r0, =0x84008000
    str r0, [r4, #0xb00]
    b usb_idle

@ Wait until long touchscreen boot transactions have finished. Never wait for
@ a USB cable, and abandon initialization if reset or FIFO flush stalls.
usb_start:
    cmp r9, #0
    beq enable_clocks
    ldr r0, =touch_state
    ldr r0, [r0]
    cmp r0, #18
    blo usb_idle
enable_clocks:
    bl usb_init
    str r0, [r5]
    b usb_idle
