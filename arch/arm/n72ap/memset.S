.syntax unified
.arm

@ Clang uses the ARM EABI byte fill for padding fixed-width text rows.
.section .text.__aeabi_memset, "ax"
.global __aeabi_memset
.type __aeabi_memset, %function
__aeabi_memset:
    cmp r1, #0
    bxeq lr
1:
    strb r2, [r0], #1
    subs r1, r1, #1
    bne 1b
    bx lr
.size __aeabi_memset, . - __aeabi_memset
