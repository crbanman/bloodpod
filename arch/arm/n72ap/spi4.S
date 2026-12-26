.syntax unified
.arm

.equ TIMER, 0x3c7000b4

.section .bss, "aw", %nobits
.balign 4
.global touch_state
touch_state:
    .space 40
packet:
    .space 4096             @ One word per 8-bit FIFO entry

.section .text.spi4, "ax"
.global touch_poll
.type touch_poll, %function
@ r9 is the main loop's touch enable flag. Zero disables future polling.
touch_poll:
    cmp r9, #1
    bne touch_active
    ldr r0, =0x3cf00144
    ldr r0, [r0]
    tst r0, #32
    bne refresh_touch
touch_active:
    mov r9, #2
    push {r4-r8, lr}
    ldr r4, =touch_state
    mov r0, r4
    mov r1, #10
    ldr r2, =packet
    mov r3, #1024
    ldr r6, =touch_image + 4
    mov r7, #256
    ldr r5, =0x3cf00144
    ldr r5, [r5]
    sub sp, sp, #8
    str r8, [sp]
    str r5, [sp, #4]
    ldr r5, =diagnostics
    ldr r12, =DIAG_WORDS
    push {r5, r12}
    push {r6, r7}
    bl traced_touch
    add sp, sp, #24
    mov r6, r0
    cmn r6, #1
    beq disabled
    cmp r6, #0
    beq wait_irq
    ldr r0, =packet
    mov r1, #1024
    ldr r2, =touch_image + 1028
    ldr r3, =48612
    str r6, [sp, #-8]!     @ Action from traced_touch
    bl spi_action
    add sp, sp, #8
    cmp r0, #0
    bne timed_out
settle:
    ldr r0, [r4, #8]
    cmp r0, #0
    blne delay_us
    pop {r4-r8, lr}
    b refresh_touch

wait_irq:
    mov r9, #1
    b settle
disabled:
    mov r9, #0
    pop {r4-r8, lr}
refresh_touch:
    ldr r0, =framebuffer
    ldr r1, =frame_pixels
    ldr r2, =touch_state
    mov r3, #10
    push {r7, r8, r12, lr}   @ Stable keys and timer, including between interrupts
    bl paint_touch
    pop {r7, r8, r12, pc}
timed_out:
    ldr r0, =diagnostics
    ldr r1, =DIAG_WORDS
    ldr r2, =TIMER
    ldr r2, [r2]
    ldr r3, [r4]
    bl spi_timeout
    str r0, [r4, #4]
    b disabled
