# The null framebuffer in boot.gdb just tripped the export's assertion.
set $fault = (unsigned int)&panic_record
define check_trap
    if $pc != (unsigned int)&halt || *(unsigned int*)&boot_status != 2 || *(unsigned int*)$fault != $arg0
        echo Wrong Blood trap reason or fatal status\n
        quit 1
    end
    if *(unsigned int*)($fault + 4) + 4 != *(unsigned int*)($fault + 8) || *(unsigned int*)($fault + 20) == 0
        echo Lost trap call or Blood site\n
        quit 1
    end
    if $arg0 != 2 && *(unsigned int*)($fb + (21 * 320 + 236) * 4) != 0xff4258
        echo Missing panic heading\n
        quit 1
    end
    if $sp != (unsigned int)&panic_stack_top || ($cpsr & 0xdf) != 0xd3
        echo Panic used the original stack or left interrupts enabled\n
        quit 1
    end
end
check_trap 3
dump binary memory assertion.bin $fault ($fault + 36)
dump binary memory assertion.xrgb $fb $end

# Open System with an empty diagnostics slice to force a real bounds trap.
reenter
continue
set $r3 = 0x200
set {unsigned int}($sp + 24) = 0
thbreak *__blood_trap_bounds_check
continue
set $trap_site = $r0
set $trap_sp = $sp
set $trap_lr = $lr
continue
check_trap 1
if *(unsigned int*)($fault + 12) != $trap_sp || *(unsigned int*)($fault + 8) != $trap_lr || *(unsigned int*)($fault + 20) != $trap_site
    echo Bounds trap context changed before capture\n
    quit 1
end
dump binary memory bounds.bin $fault ($fault + 36)
dump binary memory bounds.xrgb $fb $end

# A bad instruction with an unusable SVC stack must still reach the panel.
reenter
continue
set $bad = (unsigned int)&delay_us
set $original = *(unsigned int*)$bad
set {unsigned int}$bad = 0xe7f000f0
set $sp = 0
set $lr = 0x08012340
set $saved_status = $cpsr
set $pc = $bad
continue
if $pc != (unsigned int)&halt || *(unsigned int*)&boot_status != 5 || *(unsigned int*)$fault != 4
    echo Undefined instruction did not enter the fatal vector\n
    quit 1
end
if *(unsigned int*)($fault + 4) != $bad || *(unsigned int*)($fault + 8) != 0x08012340 || *(unsigned int*)($fault + 12) != 0 || *(unsigned int*)($fault + 16) != $saved_status
    echo Lost interrupted ARM context\n
    quit 1
end
dump binary memory undefined.xrgb $fb $end

# An unaligned doubleword access must report the load itself and FAR.
reenter
continue
set {unsigned int}$bad = 0xe1c020d0
set $r0 = $bad + 1
set $pc = $bad
continue
if $pc != (unsigned int)&halt || *(unsigned int*)$fault != 7 || *(unsigned int*)($fault + 4) != $bad || *(unsigned int*)($fault + 20) != $bad + 1
    echo Incorrect data abort PC or fault address\n
    quit 1
end
dump binary memory abort.xrgb $fb $end

set {unsigned int}$bad = $original
source ../tests/pages.gdb

# Inject an overflow trap from IRQ mode. A second fault in the renderer
# must park immediately without overwriting the first record.
reenter
continue
set $cpsr = ($cpsr & ~31) | 0x12
set $sp = (unsigned int)&irq_stack_top - 24
set $lr = 0x080147ac
set $r0 = 0x0801e400
set $pc = (unsigned int)&__blood_trap_integer_overflow
thbreak *paint_panic
continue
if $pc != (unsigned int)&paint_panic || $sp != (unsigned int)&panic_stack_top || *(unsigned int*)($fault + 12) != (unsigned int)&irq_stack_top - 24 || (*(unsigned int*)($fault + 16) & 31) != 0x12
    echo Missing IRQ context or emergency stack\n
    quit 1
end
set $r0 = 0
continue
check_trap 2
if *(unsigned int*)($fault + 8) != 0x080147ac || *(unsigned int*)($fault + 20) != 0x0801e400
    echo Nested trap overwrote the first failure\n
    quit 1
end
if *(unsigned int*)($fb - 4) != 0xabcde001 || *(unsigned int*)$end != 0xabcde002
    echo Panic overwrote a framebuffer guard\n
    quit 1
end
