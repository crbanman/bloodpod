# GDB sees physical RAM. Run actual ARM loads and stores to
# exercise translation, including with interrupts masked in SVC.
define check_abort
    set $site = $pc
    continue
    if $pc != (unsigned int)&halt || *(unsigned int*)&boot_status != 5 || *(unsigned int*)$fault != $arg0 || *(unsigned int*)($fault + 4) != $site
        x/6xw $fault
        echo Missing MMU abort or wrong faulting instruction\n
        quit 1
    end
    if *(unsigned int*)($fault + 20) != $arg1
        echo Wrong MMU fault address\n
        quit 1
    end
end

define deny_store
    reenter
    continue
    set $target = (unsigned int)$arg0
    set $saved = *(unsigned int*)$target
    set $r0 = $target
    set $r1 = ~$saved
    set $lr = (unsigned int)&halt
    set $pc = (unsigned int)&n72_write32
    check_abort 7 $target
    if *(unsigned int*)$target != $saved
        echo Read-only page changed\n
        quit 1
    end
end
deny_store &_start
deny_store &build_id
deny_store &user_main
deny_store &nand_read_seq
deny_store &touch_image
deny_store &page_tables
deny_store &alt_tables
deny_store &app_slot
deny_store &app_bundle

# LDRT performs a load with user permissions even from supervisor mode.
define deny_user_load
    reenter
    continue
    set {unsigned int}$bad = 0xe4b01000
    set $r0 = (unsigned int)$arg0
    set $pc = $bad
    check_abort 7 ((unsigned)$arg0)
end
deny_user_load &packet
deny_user_load &user_stack_top
deny_user_load &app_staging
deny_user_load &app_overrides
deny_user_load 0x08400000
deny_user_load 0x0a800000

# A real push across each boundary must fault before the next turn.
# Substitute MOV SP, r0 and PUSH {r0} in the same test-only text slot
# used for undefined instructions. GDB writes use physical RAM.
set $second = *(unsigned int*)($bad + 4)
set {unsigned int}$bad = 0xe1a0d000
set {unsigned int}($bad + 4) = 0xe52d0004
define overflow_stack
    reenter
    continue
    set $cpsr = ($cpsr & ~31) | $arg1
    set $r0 = (unsigned int)$arg0 + 4096
    set $pc = $bad
    stepi
    set $expected = (unsigned int)$arg0 + 4092
    check_abort $arg2 $expected
    if (*(unsigned int*)($fault + 16) & 31) != $arg1
        echo Lost stack fault mode\n
        quit 1
    end
end
overflow_stack &svc_guard 0x13 10
dump binary memory svc-overrun.xrgb $fb $end
overflow_stack &irq_guard 0x12 11
dump binary memory irq-overrun.xrgb $fb $end
overflow_stack &panic_guard 0x13 12
set {unsigned int}$bad = $original
set {unsigned int}($bad + 4) = $second

# Both the null page and the unused part of the window must be absent.
define deny_load
    reenter
    continue
    set $r0 = (unsigned int)$arg0
    set $lr = (unsigned int)&halt
    set $pc = (unsigned int)&n72_read32
    check_abort 7 ((unsigned)$arg0)
end
deny_load 0
deny_load &stack_top
deny_load &user_guard
deny_load &image_end
deny_load 0x0fb00000
deny_load $end
