# Cortex-A8 only. The same ARMv6 image must reject execution outside
# kernel text and deny user mode access even to executable kernel pages.
define deny_fetch
    continue
    if $pc != (unsigned int)&paint
        echo Failed to boot before instruction fetch test\n
        quit 1
    end
    set $cpsr = ($cpsr & ~31) | $arg1
    set $pc = (unsigned int)$arg0
    set $site = $pc
    continue
    set $fault = (unsigned int*)&panic_record
    if $pc != (unsigned int)&halt || $fault[0] != 6 || $fault[1] != $site || ($fault[4] & 31) != $arg1
        echo Expected prefetch abort at the denied address\n
        quit 1
    end
    reenter
end
deny_fetch &packet 0x13
deny_fetch &user_data 0x10
deny_fetch &user_stack 0x10
deny_fetch &ro_start 0x13
deny_fetch &page_tables 0x13
deny_fetch &app_staging 0x13
deny_fetch &app_overrides 0x13
deny_fetch &app_bundle 0x13
deny_fetch $fb 0x13
deny_fetch &backbuffer 0x13
deny_fetch 0x08400000 0x13
deny_fetch 0x0a800000 0x13
deny_fetch &n72_read32 0x10
