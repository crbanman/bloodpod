.syntax unified
.arm
.fpu vfpv2

@ User entry stubs. No address comes from USB.
.section .user, "ax"
.global user_progress
.type user_progress, %function
user_progress:
    ldr r1, =user_data
    str r0, [r1, #4]
    ldr r0, [r1]
    bx lr

user_done:
    cmp r0, #1
    bne unexpected_exit
    ldr r1, =boot_status
.global user_probe
user_probe:
    ldr r0, [r1]              @ Must cause a user read permission abort
unexpected_exit:
    svc #0                    @ Timeout or failed isolation
    b unexpected_exit
    .ltorg

app_return:
    cmp r0, #1
    bne unexpected_exit
app_done:
    svc #1
    b unexpected_exit

.section .bss, "aw", %nobits
.balign 4
user_context:
    .space 17 * 4             @ r0-r14, PC, CPSR. Never mapped for the user.
.balign 8
.global user_vfp_context
user_vfp_context:
    .space 32 * 4             @ d0-d15 (128 bytes)
    .space 4                  @ FPSCR (default 0x03000000 RunFast: DN|FZ)
.global user_active
user_active:
    .space 4

.section .text.user_slice, "ax"
@ Enter a resident app's isolated address space (r0=mode: 1 fresh / 2 resume,
@ r1=abi_words, r2=l1_phys, r3=asid). Switches TTBR0 + CONTEXTIDR per ARM1176 TRM 6.5.2.
.global app_slice
.type app_slice, %function
app_slice:
    mrs r12, cpsr
    push {r4-r12, lr}
    mov r4, r2                 @ l1_phys
    mov r5, r3                 @ asid
    cmp r0, #2
    beq switch_app_space
    ldr r0, =user_context
    mov r2, r1                 @ abi_words -> user r1
    ldr r1, =user_data         @ user_data VA -> user r0
    stmia r0!, {r1, r2}
    mov r2, #0
    mov r3, #11
1:
    str r2, [r0], #4
    subs r3, r3, #1
    bne 1b
    ldr r1, =user_stack_top
    ldr r2, =app_return
    ldr r3, =app_main
    mov r6, #0x150
    stm r0, {r1-r3, r6}
    bl reset_vfp_context
switch_app_space:
    mov r0, #0
    mcr p15, 0, r0, c13, c0, 1 @ CONTEXTIDR = 0 (kernel ASID)
    mcr p15, 0, r0, c7, c5, 4  @ ISB
    mcr p15, 0, r4, c2, c0, 0  @ TTBR0 = app l1_phys
    mcr p15, 0, r0, c7, c5, 4  @ ISB
    mcr p15, 0, r5, c13, c0, 1 @ CONTEXTIDR = app asid
    mcr p15, 0, r0, c7, c5, 4  @ ISB
    mov r1, #2
    b enter_user

.global user_slice
.type user_slice, %function
user_slice:
    mrs r12, cpsr
    push {r4-r12, lr}         @ The kernel continuation lives on SVC's stack
    ldr r0, =timer_stats
    ldr r0, [r0]
    cmp r0, #1
    bne slice_done
    ldr r0, =user_report
    ldr r0, [r0, #4]
    cmp r0, #0
    bne resume_user

    @ Clear both writable regions without touching the stack guard.
    mov r2, #0
    .macro clear_region first, end
    ldr r0, =\first
    ldr r1, =\end
1:
    str r2, [r0], #4
    cmp r0, r1
    blo 1b
    .endm
    clear_region user_data, user_guard
    clear_region user_stack, user_stack_top
    ldr r0, =user_context
    mov r3, #13
1:
    str r2, [r0], #4
    subs r3, r3, #1
    bne 1b
    ldr r2, =user_done
    ldr r3, =user_main
    mov r4, #0x150            @ ARM user mode, A/F masked, IRQ enabled
    stm r0, {r1-r4}
    bl reset_vfp_context

resume_user:
    mov r1, #1
enter_user:
    ldr r0, =user_active
    str r1, [r0]
    mov r0, #0x40000000       @ FPEXC.EN = 1, clear EX/DEX
    vmsr fpexc, r0
    ldr r0, =user_vfp_context
    vldmia r0!, {d0-d15}
    ldr r1, [r0]
    vmsr fpscr, r1
    ldr lr, =user_context
    ldr r0, [lr, #64]
    msr spsr_cxsf, r0
    ldmia lr, {r0-r14}^
    nop
    ldr lr, [lr, #60]
    movs pc, lr

@ Zero d0-d15 and configure VFP11 RunFast (DN|FZ) so subnormals flush cleanly
@ in hardware without triggering VFP bounce traps on ARM1176JZF-S silicon.
reset_vfp_context:
    ldr r0, =user_vfp_context
    mov r2, #0
    mov r3, #32
1:
    str r2, [r0], #4
    subs r3, r3, #1
    bne 1b
    mov r2, #0x03000000
    str r2, [r0]
    bx lr

@ irq_entry has acknowledged the source and preserved the six volatile
@ registers on the IRQ stack. Save the interrupted user bank, including
@ its SP and LR, before switching back to the parked supervisor.
.global user_preempt
user_preempt:
    ldr r1, =user_active
    ldr r1, [r1]
    cmp r1, #1
    cmpne r1, #2
    bne panic_reserved
    vmrs r0, fpexc
    tst r0, #0x80000000       @ Pending VFP bounce? Fault user instead of trapping in IRQ
    addne sp, sp, #24
    movne r2, #4
    bne return_to_kernel
    ldr r1, =user_vfp_context
    vstmia r1!, {d0-d15}
    vmrs r0, fpscr
    str r0, [r1]
    ldr r1, =user_context
    mrs r0, spsr
    str r0, [r1, #64]
    ldr r0, [sp, #20]
    sub r0, r0, #4
    str r0, [r1, #60]
    pop {r0-r3, r12, lr}
    ldr lr, =user_context
    stmia lr, {r0-r14}^
    nop
    mov r2, #0                @ Preempted, no output published
    b return_to_kernel

@ From arm_fault, with IRQ masked and no use of the faulting stack.
.global user_fault
user_fault:
    ldr r2, =user_active
    ldr r2, [r2]
    cmp r2, #2
    bne probe_fault
    @ Accept only the completion SVC from the fixed return stub.
    mov r2, r0
    cmp r0, #5
    ldreq r3, =app_done
    cmpeq r1, r3
    moveq r2, #1
    b return_to_kernel
probe_fault:
    ldr r2, =user_report
    str r0, [r2, #12]
    str r1, [r2, #16]
    cmp r0, #7
    bne return_to_kernel
    mrc p15, 0, r0, c6, c0, 0
    mrc p15, 0, r1, c5, c0, 0
    str r0, [r2, #20]
    str r1, [r2, #24]

return_to_kernel:
    cpsid if, #0x13
    ldr r12, [sp, #32]        @ Restore the supervisor's interrupt masks
    msr cpsr_cxsf, r12
    ldr r0, =user_active
    ldr r3, [r0]
    mov r1, #0
    str r1, [r0]
    vmsr fpexc, r1            @ Disable VFP11 (and clear any EX) in kernel mode
    cmp r3, #2
    bne slice_done
    @ Restore base kernel map and ASID 0 without flushing caches or other ASIDs.
    mcr p15, 0, r1, c13, c0, 1
    mcr p15, 0, r1, c7, c5, 4
    ldr r0, =page_tables
    mcr p15, 0, r0, c2, c0, 0
    mcr p15, 0, r1, c7, c5, 4
    mov r0, r2
    pop {r4-r12, pc}
slice_done:
    ldr r0, =timer_stats
    ldr r0, [r0]
    ldr r1, =user_probe
    ldr r2, =boot_status
    push {r0-r3}              @ Timer mode, probe PC, target and padding
    ldr r0, =user_data
    mov r1, #2
    push {r0, r1}
    ldr r0, =user_report
    mov r1, #7
    ldr r2, =event_state
    ldr r3, =STATE_WORDS
    bl user_result
    add sp, sp, #24
    pop {r4-r12, pc}

.section .bundle, "a"
.incbin "build/apps.bundle"

@ ARM1176 cache, TLB and bulk memory primitives for per-app address spaces.
.section .text.mmu, "ax"
.global n72_ram_read, n72_ram_write
.type n72_ram_read, %function
n72_ram_read:
    ldr r0, [r0]
    bx lr
.type n72_ram_write, %function
n72_ram_write:
    str r1, [r0]
    bx lr

.global n72_clean_range
.type n72_clean_range, %function
n72_clean_range:
    cmp r1, #0
    bxeq lr
    add r1, r0, r1
    bic r0, r0, #31
1:
    mcr p15, 0, r0, c7, c10, 1 @ Clean D-cache line by MVA
    add r0, r0, #32
    cmp r0, r1
    blo 1b
    mov r0, #0
    mcr p15, 0, r0, c7, c10, 4 @ DSB
    bx lr

.global n72_flush_asid
.type n72_flush_asid, %function
n72_flush_asid:
    mov r1, #0
    mcr p15, 0, r1, c7, c10, 4 @ DSB
    mcr p15, 0, r1, c7, c5, 0  @ Invalidate I-cache
    and r0, r0, #255
    mcr p15, 0, r0, c8, c7, 2  @ Invalidate unified TLB entries for ASID
    mcr p15, 0, r1, c7, c10, 4 @ DSB
    mcr p15, 0, r1, c7, c5, 4  @ ISB
    bx lr

.global n72_zero_words
.type n72_zero_words, %function
n72_zero_words:
    push {r4-r9, lr}
    mov r2, #0
    mov r3, #0
    mov r4, #0
    mov r5, #0
    mov r6, #0
    mov r7, #0
    mov r8, #0
    mov r9, #0
1:
    cmp r1, #8
    blo 2f
    stmia r0!, {r2-r9}
    sub r1, r1, #8
    b 1b
2:
    cmp r1, #0
    beq 3f
    str r2, [r0], #4
    sub r1, r1, #1
    b 2b
3:
    pop {r4-r9, pc}

.global n72_copy_words
.type n72_copy_words, %function
n72_copy_words:
    push {r4-r10, lr}
1:
    cmp r2, #8
    blo 2f
    ldmia r1!, {r3-r10}
    stmia r0!, {r3-r10}
    sub r2, r2, #8
    b 1b
2:
    cmp r2, #0
    beq 3f
    ldr r3, [r1], #4
    str r3, [r0], #4
    sub r2, r2, #1
    b 2b
3:
    pop {r4-r10, pc}

@ Expand a 160x240 XRGB8888 surface at src (r1) into a 320x480 framebuffer at dst (r0).
.global n72_blit_2x
.type n72_blit_2x, %function
n72_blit_2x:
    push {r4-r11, lr}
    mov r12, #240
1:
    add r2, r0, #1280
    mov r3, #40
2:
    ldmia r1!, {r4, r6, r8, r10}
    mov r5, r4
    mov r7, r6
    mov r9, r8
    mov r11, r10
    stmia r0!, {r4-r11}
    stmia r2!, {r4-r11}
    subs r3, r3, #1
    bne 2b
    mov r0, r2
    subs r12, r12, #1
    bne 1b
    pop {r4-r11, pc}
