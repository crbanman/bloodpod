.syntax unified
.arm
.section .text.panic, "ax"

@ Blood calls the trap with the site descriptor in r0. BL overwrote LR,
@ so the preceding ARM instruction is the trap call, not a caller frame.
.macro trap name, reason
.global __blood_trap_\name
.type __blood_trap_\name, %function
__blood_trap_\name:
    mov r5, r0
    mov r0, #\reason
    b blood_fault
.endm
trap bounds_check, 1
trap integer_overflow, 2
trap assertion_failed, 3

blood_fault:
    mrs r4, cpsr
    cpsid if
    sub r1, lr, #4
    b capture

@ All kernel code is ARM state. Take the exception PC and saved status
@ before switching back to the interrupted SVC or IRQ register bank.
.macro exception name, reason, offset=4
.global panic_\name
panic_\name:
    cpsid if
    mov r0, #\reason
    sub r1, lr, #\offset
    b arm_fault
.endm
exception undefined, 4
exception svc, 5
exception prefetch, 6
exception data, 7, 8
exception fiq, 8
exception reserved, 9

arm_fault:
    mrs r4, spsr
    @ Only synchronous exceptions from a dispatched user context recover.
    and r3, r4, #31
    cmp r3, #0x10
    bne fatal
    cmp r0, #7
    bhi fatal
    ldr r3, =user_active
    ldr r3, [r3]
    cmp r3, #1
    cmpne r3, #2
    beq user_fault
fatal:
    mov r5, #0
    cmp r0, #7
    bne select_bank
    mrc p15, 0, r5, c6, c0, 0    @ Preserve the exact fault address
    mov r3, r5, lsr #12
    ldr r2, =svc_guard
    cmp r3, r2, lsr #12
    moveq r0, #10
    ldr r2, =irq_guard
    cmp r3, r2, lsr #12
    moveq r0, #11
    ldr r2, =panic_guard
    cmp r3, r2, lsr #12
    moveq r0, #12
select_bank:
    and r3, r4, #31
    cps #0x13
    cmp r3, #0x12
    bne capture
    cps #0x12

capture:
    mov r2, lr
    mov r3, sp
    cps #0x13
    ldr sp, =panic_stack_top
    @ No stack use before this point. Preserve the first fault even if
    @ the renderer itself traps. Never retry the framebuffer on reentry.
    ldr r6, =panic_record
    ldr r7, [r6]
    cmp r7, #0
    bne halt
    stmia r6, {r0-r5}
    bl silence_audio
    ldr r0, [r6]
    cmp r0, #3
    movls r7, #2
    movhi r7, #5
    ldr r1, =boot_status
    str r7, [r1]
    ldr r0, =uptime_seconds
    ldr r0, [r0]
    str r0, [r6, #24]
    ldr r0, =build_id
    ldm r0, {r1, r2}
    rev r1, r1
    rev r2, r2
    str r1, [r6, #28]
    str r2, [r6, #32]
    bl submitted_frame
    ldr r1, =frame_pixels
    mov r2, r6
    mov r3, #9
    bl paint_panic
    mov r0, r7
    b finish

.section .bss, "aw", %nobits
.balign 4
.global panic_record
panic_record:
    .space 9 * 4
