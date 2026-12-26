.syntax unified
.arm

.equ OTG, 0x38400000
.equ PHY, 0x3c400000
.global DIAG_WORDS
.equ DIAG_WORDS, 16 + 64 * 12

.section .bss, "aw", %nobits
.balign 64
usb_rx:
    .space 64
usb_tx:
    .space 64
usb_state:
    .space 4             @ 0 cold, 1 listening, 2 restart status IN, -1 unavailable
.global diagnostics
diagnostics:
    .space DIAG_WORDS * 4

.section .text.usb, "ax"
.global usb_poll
.type usb_poll, %function
@ Polled DWC2 device. Only EP0 can DMA, to two fixed uncached buffers.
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
check_out:
    tst r7, #0x80000
    beq check_in
    ldr r0, [r4, #0xb08]       @ DOEPINT0
    str r0, [r4, #0xb08]
    tst r0, #8
    bne setup_received
    tst r0, #5
    bne listen
check_in:
    tst r7, #0x40000
    beq usb_idle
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
    ldr r0, =diagnostics
    ldr r1, =DIAG_WORDS
    ldr r2, =usb_tx
    mov r3, #16
    ldr r6, =usb_rx
    ldm r6, {r6, r7}
    push {r6-r8, r12}
    bl usb_setup
    add sp, sp, #16
    cmn r0, #1
    beq reject_request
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
    mov r0, #0x1000
    str r0, [r4, #0x14]
    ldr r1, =diagnostics
    mov r0, #0
    str r0, [r1]               @ forget configuration, preserve log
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
    mvn r0, #0
    str r0, [r5]
    ldr r6, =0x3c500000
    ldr r0, [r6, #0x48]
    bic r0, r0, #4
    str r0, [r6, #0x48]
    ldr r0, [r6, #0x4c]
    bic r0, r0, #8
    str r0, [r6, #0x4c]
    ldr r0, =10000
    bl delay_us
    @ S5L8720 partial power-down exits in this order before the PLL can lock.
    ldr r6, [r4, #0xe00]
    bic r6, r6, #1
    str r6, [r4, #0xe00]
    mov r0, #5
    bl delay_us
    bic r6, r6, #4
    str r6, [r4, #0xe00]
    mov r0, #5
    bl delay_us
    bic r6, r6, #8
    str r6, [r4, #0xe00]
    bic r6, r6, #2
    str r6, [r4, #0xe00]
    mov r0, #100
    bl delay_us
    ldr r6, =PHY
    mov r0, #0
    str r0, [r6]
    mov r0, #6
    str r0, [r6, #0x1c]
    ldr r0, =0xe3f
    str r0, [r6, #0x44]
    mov r0, #10
    bl delay_us
    ldr r0, [r6, #4]
    bic r0, r0, #3
    orr r0, r0, #1
    str r0, [r6, #4]
    mov r0, #1
    str r0, [r6, #8]
    mov r0, #20
    bl delay_us
    mov r0, #0
    str r0, [r6, #8]
    mov r0, #1000
    bl delay_us
    ldr r0, [r4, #0x40]        @ GSNPSID
    mov r0, r0, lsr #16
    ldr r1, =0x4f54
    cmp r0, r1
    bne usb_idle

    .macro reset_command value, mask
        ldr r0, =\value
        str r0, [r4, #0x10]
        ldr r1, =200000
1:
        ldr r0, [r4, #0x10]
        tst r0, #\mask
        beq 2f
        subs r1, r1, #1
        bne 1b
        b usb_idle
2:
    .endm
    reset_command 1, 1
    mov r0, #100
    bl delay_us
    ldr r0, =0x1708            @ UTMI+ 16-bit, turnaround 5
    str r0, [r4, #0xc]
    mov r0, #2
    str r0, [r4, #0x804]       @ soft disconnect during setup
    mov r0, #0x40000
    str r0, [r4, #0x800]
    mov r0, #1024
    str r0, [r4, #0x24]
    ldr r0, =0x04000400
    str r0, [r4, #0x28]
    reset_command 0x10, 0x10
    reset_command 0x420, 0x20
    mov r0, #13
    str r0, [r4, #0x810]
    str r0, [r4, #0x814]
    ldr r0, =0x10001
    str r0, [r4, #0x81c]
    mvn r0, #0
    str r0, [r4, #0x14]
    ldr r0, =0xc3000
    str r0, [r4, #0x18]
    mov r0, #0x27              @ DMA, INCR4. CPU IRQs remain masked.
    str r0, [r4, #8]
    ldr r0, =10000
    bl delay_us
    mov r0, #1
    str r0, [r5]
    mov r0, #0
    str r0, [r4, #0x804]
    b usb_idle
