.syntax unified
.arm
.section .text.panic, "ax"

@ Test both guard words without using a potentially damaged stack.
.macro guard base, failed
    ldr r1, =\base
    ldm r1, {r2, r3}
    ldr r1, =stack_fill
    cmp r2, r1
    cmpeq r3, r1
    bne \failed
.endm

.global check_stacks
check_stacks:
    guard panic_guard, bad_panic_stack
    mov r0, #10
    guard svc_guard, stack_fault
    mov r0, #11
    guard irq_guard, stack_fault
    bx lr

stack_fault:
    mov r5, #0
    b blood_fault

bad_panic_stack:
    cpsid if
    mov r0, #6
    b finish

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
    mov r5, #0
    cmp r0, #7
    mrceq p15, 0, r5, c6, c0, 0   @ Raw fault address on a data abort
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
    guard panic_guard, bad_panic_stack
    ldr r0, =framebuffer
    ldr r1, =frame_pixels
    mov r2, r6
    mov r3, #9
    bl paint_panic
    guard panic_guard, bad_panic_stack
    mov r0, r7
    b finish

.section .bss, "aw", %nobits
.balign 4
.global panic_record
panic_record:
    .space 9 * 4
