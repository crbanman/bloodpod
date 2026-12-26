.syntax unified
.arm
.section .text.boot, "ax"
.global _start
.type _start, %function
_start:
    @ Enter in privileged ARM state with an identity map and caches disabled.
    cpsid if
    ldr sp, =stack_top
    ldr r0, =bss_start
    ldr r1, =bss_end
    mov r2, #0
1:
    cmp r0, r1
    strlo r2, [r0], #4
    blo 1b

    ldr r0, =framebuffer
    ldr r1, =frame_pixels
    bl paint
    b finish

.global __blood_trap_assertion_failed
.type __blood_trap_assertion_failed, %function
__blood_trap_assertion_failed:
    mov r0, #2

finish:
    ldr r1, =boot_status
    str r0, [r1]
    @ Drain the ARM1176 write buffer before parking the CPU.
    mov r2, #0
    mcr p15, 0, r2, c7, c10, 4
.global halt
halt:
    b halt

.section .bss, "aw", %nobits
.balign 4
.global boot_status
boot_status:
    .space 4
