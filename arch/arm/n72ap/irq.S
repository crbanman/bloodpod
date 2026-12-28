.syntax unified
.arm
.section .text.irq, "ax"
.balign 32
vectors:
    b panic_reserved
    b panic_undefined
    b panic_svc
    b panic_prefetch
    b panic_data
    b panic_reserved
    b irq_entry
    b panic_fiq

irq_entry:
    @ IRQ has banked sp/lr. Preserve every unbanked caller-saved register.
    push {r0-r3, r12, lr}
    ldr r0, =timer_stats
    mov r1, #4
    ldr r2, =event_queue
    ldr r3, =EVENT_WORDS
    bl timer_irq
    mcr p15, 0, r0, c7, c10, 4
    @ Accept at most one interrupt per window, even for a stuck level.
    mrs r0, spsr
    and r1, r0, #31
    cmp r1, #0x10
    beq user_preempt
    orr r0, r0, #0x80
    msr spsr_c, r0
    pop {r0-r3, r12, lr}
    subs pc, lr, #4

.global vectors_init
vectors_init:
    cps #0x12
    ldr sp, =irq_stack_top
    cps #0x13
    ldr r0, =vectors
    mcr p15, 0, r0, c12, c0, 0
    mrc p15, 0, r0, c1, c0, 0
    bic r0, r0, #(1 << 13)     @ low vectors via VBAR
    bic r0, r0, #(1 << 24)     @ software dispatch
    mcr p15, 0, r0, c1, c0, 0
    mcr p15, 0, r0, c7, c5, 4
    bx lr

.global irq_init
.type irq_init, %function
irq_init:
    push {r4-r6, lr}
    bl timer_init
    ldr r4, =timer_stats
    mov r6, #2
probe_again:
    mov r0, r4
    mov r1, #4
    bl timer_probe
    cmp r0, #0
    beq probe_done
    ldr r5, [r4, #4]
    bl irq_window
    ldr r0, [r4]
    cmp r0, #0
    bne probe_done
    ldr r0, [r4, #4]
    cmp r0, r5
    beq missed
    subs r6, r6, #1
    bne probe_again
    mov r0, #1
    str r0, [r4]
probe_done:
    pop {r4-r6, pc}

@ Keep IRQ masked across WFI. A pending level wakes the core even if it
@ arrives before the wait. Dispatch only after the N72 settling interval.
.global irq_idle
.type irq_idle, %function
irq_idle:
    ldr r0, =timer_stats
    ldr r1, [r0]
    cmp r1, #1
    bxne lr
    push {r4-r6, lr}
    mov r4, r0
    ldr r5, [r4, #4]
    @ Only CLKCON0[3:0] changes. Keep the saved word and address in
    @ registers through the settling loop. CLKCON0 stays uncached.
    ldr r0, =idle_stats
    ldr r1, [r0, #32]
    mov r3, #0
    subs r1, r1, #1
    beq wait_ready
    ldr r3, =0x3c500000
    ldr r12, [r3]
    tst r12, #15
    bne clock_fault
    orr r1, r12, r1
    str r1, [r3]
    ldr r2, [r3]
    cmp r2, r1
    beq wait_ready
    str r12, [r3]
    ldr r2, [r3]
clock_fault:
    mov r1, #1
    str r1, [r0, #40]          @ Disable further slowdown attempts
    str r1, [r0, #32]
    mov r3, #0
wait_ready:
    ldr r2, =0x3c7000b4
    mov r1, #1200
    .balign 32
    ldr r6, [r2]             @ Timer F before the wait window
    mcr p15, 0, r0, c7, c10, 4
wait_tick:
    mcr p15, 0, r0, c7, c0, 4
    1: subs r1, r1, #1
    bne 1b
    ldr r1, [r2]             @ First read after the settling interval
    sub r1, r1, r6
    ldr r2, =idle_stats
    cmp r3, #0
    beq wait_count
    str r12, [r3]
    ldr r0, [r3]              @ Restore and verify before opening the IRQ window
    cmp r0, r12
    movne r0, #2
    strne r0, [r2, #40]
    ldr r0, [r2, #36]
    add r0, r0, #1
    str r0, [r2, #36]
wait_count:
    ldr r0, [r2]
    add r0, r0, r1
    str r0, [r2]
    bl irq_window
    ldr r0, [r4]
    cmp r0, #1
    bne probe_done
    ldr r0, [r4, #4]
    cmp r0, r5
    beq missed
    ldr r0, [r4, #8]
    add r0, r0, #1
    str r0, [r4, #8]
    pop {r4-r6, pc}
missed:
    mov r0, r4
    mov r1, #4
    bl timer_missed
    pop {r4-r6, pc}

.global irq_window
irq_window:
    cpsie i
    mcr p15, 0, r0, c7, c5, 4
    nop
    nop
    cpsid i
    bx lr
