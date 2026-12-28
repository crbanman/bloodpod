.syntax unified
.arm

@ A Blood trap terminates the user call via the undefined instruction
@ vector. No privileged runtime or kernel symbol is linked into the app.
.section .text.app_trap, "ax"
.global __blood_trap_bounds_check, __blood_trap_integer_overflow, __blood_trap_assertion_failed
__blood_trap_bounds_check:
__blood_trap_integer_overflow:
__blood_trap_assertion_failed:
    udf #0

@ User-mode word access into the app's MMU-mapped private arena (0x40000000+).
@ Out-of-range accesses raise a user data abort contained by the kernel.
.section .text.app_arena, "ax"
.global app_arena_read, app_arena_write
.type app_arena_read, %function
app_arena_read:
    ldr r0, [r0]
    bx lr
.type app_arena_write, %function
app_arena_write:
    str r1, [r0]
    bx lr
