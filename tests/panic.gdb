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

# Open the console with an empty touch slice to force a real bounds trap.
set $pc = (unsigned int)&_start
continue
set $r3 = 0x100
set {unsigned int}($sp + 12) = 0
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
set $pc = (unsigned int)&_start
continue
set $bad = (unsigned int)&packet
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
set $pc = (unsigned int)&_start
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

# A damaged guard must be fatal on the next turn, even with no USB host.
define break_guard
    set $pc = (unsigned int)&_start
    continue
    check_frame
    set {unsigned int}($arg0) = 0
    continue
    if $pc != (unsigned int)&halt || *(unsigned int*)&boot_status != $arg1 || *(unsigned int*)$fault != $arg2
        echo Wrong response to damaged stack guard\n
        quit 1
    end
end
break_guard ((unsigned)&svc_guard+4) 5 10
dump binary memory svc-overrun.xrgb $fb $end
break_guard &irq_guard 5 11
dump binary memory irq-overrun.xrgb $fb $end
break_guard &panic_guard 6 0
if *(unsigned int*)((unsigned int)&panic_stack_top - 4) != (unsigned int)&stack_fill
    echo Used the damaged panic stack\n
    quit 1
end

# Inject an overflow trap from IRQ mode. A second fault in the renderer
# must park immediately without overwriting the first record.
set $pc = (unsigned int)&_start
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
