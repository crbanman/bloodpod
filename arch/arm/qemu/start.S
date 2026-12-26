.syntax unified
.arm
.section .text.boot, "ax"
.global _start
.type _start, %function
_start:
    ldr sp, =stack_top
    ldr r0, =framebuffer
    ldr r1, =frame_pixels
    bl paint
    b exit_qemu

.global __blood_trap_assertion_failed_id
.type __blood_trap_assertion_failed_id, %function
__blood_trap_assertion_failed_id:
    mov r0, #2

exit_qemu:
    @ ARM semihosting SYS_EXIT_EXTENDED takes a reason and a status.
    mov r2, r0
    ldr r1, =0x20026
    push {r1, r2}
    mov r1, sp
    mov r0, #0x20
    svc #0x123456
    b .

.section .stack, "aw", %nobits
.balign 8
.space 16384
