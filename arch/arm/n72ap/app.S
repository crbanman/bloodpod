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
