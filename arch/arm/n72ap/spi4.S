.syntax unified
.arm

.equ SPI4, 0x3e100000
.equ FSEL, 0x3cf001e0
.equ TIMER, 0x3c7000b4
.equ MODE3, 0x401e
.equ STATUS_CLEAR, 0x0040000f

.section .bss, "aw", %nobits
.balign 4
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
    ldr r0, =0x3cf001a4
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
    push {r6, r7}
    bl touch_step
    add sp, sp, #8
    mov r6, r0
    cmn r6, #1
    beq disabled
    cmp r6, #0
    beq wait_irq
    cmp r6, #1
    beq init_spi
    cmp r6, #2
    ldreq r0, =FSEL
    ldreq r1, =0xa060e        @ GPIO 86 reset low
    streq r1, [r0]
    beq settle
    cmp r6, #3
    ldreq r0, =touch_image + 1028
    ldreq r1, =48612
    moveq r2, #6
    movne r2, r6, lsr #16
    uxthne r1, r6
    ldrne r0, =packet
    bl exchange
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
    ldr r2, [r4]
    mov r2, r2, lsl #16
    orr r2, r2, #0x41000000
    str r2, [r4, #4]
    b disabled

init_spi:
    ldr r0, =FSEL
    ldr r1, =0xa070f         @ GPIO 87 CS high
    str r1, [r0]
    ldr r1, =0xa060f         @ GPIO 86 reset high
    str r1, [r0]
    ldr r1, =0xd0500         @ GPIO 109 data-ready input, active low
    str r1, [r0]
    ldr r0, =0x3c500000
    ldr r1, [r0, #0x58]
    bic r1, r1, #0x10
    str r1, [r0, #0x58]
    ldr r1, [r0, #0x6c]
    bic r1, r1, #0x100000
    str r1, [r0, #0x6c]
    b settle

@ Timer F subtraction also works across wrap. Bound spins if the clock stops.
delay_us:
    ldr r1, =TIMER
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

@ r0 buffer, r1 count, r2 divider. The firmware is packed and transmit-only.
@ Other exchanges replace sent words in place, keeping <=16 bytes in flight.
exchange:
    push {r4-r11, r12, lr}
    mov r4, r0
    mov r5, r1
    mov r6, r2
    ldr r7, =SPI4
    ldr r8, =MODE3
    str r8, [r7, #4]
    mov r0, #2
    str r0, [r7, #12]
    ldr r0, =STATUS_CLEAR
    str r0, [r7, #8]
    mov r0, #1
    str r0, [r7]
    ldr r0, =FSEL
    ldr r1, =0xa070e
    str r1, [r0]
    mov r0, #10
    bl delay_us
    str r6, [r7, #0x30]
    mov r0, #0
    str r0, [r7, #0x38]
    mov r0, #13             @ enable and reset both FIFOs
    str r0, [r7]
    str r5, [r7, #0x34]
    str r5, [r7, #0x4c]
    orr r0, r8, #0x20
    str r0, [r7, #4]
    mov r9, #0              @ sent
    mov r10, #0             @ received
    mov r11, #16
    bl fill_fifo
    ldr r0, =0x2041be
    str r0, [r7, #4]
    ldr r11, =TIMER
    ldr r8, [r11]
    ldr r12, =2000000
rx_poll:
    ldr r0, [r7, #8]
    mov r0, r0, lsr #11
    ands r0, r0, #31
    bne drain_fifo
    ldr r1, [r11]
    sub r1, r1, r8
    cmp r1, #0x4000
    bhs timeout
    subs r12, r12, #1
    bne rx_poll
timeout:
    mov r5, #1
    b deselect
drain_fifo:
    sub r1, r9, r10
    cmp r0, r1
    bhi timeout
    mov r3, r0
1:
    ldr r1, [r7, #0x20]
    uxtb r1, r1
    cmp r5, #1024
    strls r1, [r4, r10, lsl #2]
    add r10, r10, #1
    subs r3, r3, #1
    bne 1b
    cmp r10, r5
    beq complete
    mov r11, r0
    bl fill_fifo
    ldr r11, =TIMER
    ldr r8, [r11]
    ldr r12, =2000000
    b rx_poll

fill_fifo:
    cmp r9, r5
    bxhs lr
    cmp r5, #1024
    ldrbhi r1, [r4, r9]
    ldrls r1, [r4, r9, lsl #2]
    str r1, [r7, #0x10]
    add r9, r9, #1
    subs r11, r11, #1
    bne fill_fifo
    bx lr

complete:
    mov r5, #0
deselect:
    ldr r0, =MODE3
    str r0, [r7, #4]
    ldr r0, =STATUS_CLEAR
    str r0, [r7, #8]
    cmp r6, #12
    movls r0, #10
    ldrhi r0, =10010
    bl delay_us
    ldr r0, =FSEL
    ldr r1, =0xa070f
    str r1, [r0]
    mov r0, #0
    str r0, [r7]
    mov r0, r5
    pop {r4-r11, r12, pc}
