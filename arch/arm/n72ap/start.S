.syntax unified
.arm
.section .text.boot, "ax"
.global _start
.type _start, %function
_start:
    @ Check little-endian SVC and SCTLR.M/C/I before using the stack or RAM.
    mrs r0, cpsr
    and r1, r0, #0x1f
    cmp r1, #0x13
    bne bad_entry
    tst r0, #0x200
    bne bad_entry
    cpsid if
    mrc p15, 0, r0, c1, c0, 0
check_sctlr:
    tst r0, #5
    tsteq r0, #0x1000
    bne bad_entry
    ldr sp, =stack_top
    ldr r0, =bss_start
    ldr r1, =bss_end
    mov r2, #0
1:
    cmp r0, r1
    strlo r2, [r0], #4
    blo 1b

    @ U-Boot must leave CLCD and VIDCON0 enabled, with window 0 packed at (0,0).
    ldr r3, =0x38900000
    ldr r0, [r3]
    add r1, r3, #0x1b00
    ldr r1, [r1, #0x10]
    and r0, r0, r1
    tst r0, #1
    beq bad_display

    .macro require_window offset, value
        ldr r0, [r3, #\offset]
        ldr r1, =\value
        cmp r0, r1
        bne bad_display
    .endm
    require_window 0x20, 0x200700    @ 32-bit XRGB
    require_window 0x24, framebuffer
    require_window 0x28, 320         @ pitch in pixels
    require_window 0x2c, 0           @ origin
    require_window 0x30, 0x014001e0  @ width << 16 | height

    ldr r4, =0x3c7000b4  @ Timer F count, configured by U-Boot
    ldr r5, [r4]
    mov r6, #0
draw:
    ldr r0, =framebuffer
    ldr r1, =frame_pixels
    mov r2, r6
    bl paint
    cmp r0, #0
    bne finish
    mcr p15, 0, r0, c7, c10, 4
poll_timer:
    mov r0, r5
    ldr r1, [r4]
    bl marker_phase
    cmp r0, r6
    beq poll_timer
    mov r6, r0
    b draw

bad_entry:
    b bad_entry
bad_display:
    mov r0, #3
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
