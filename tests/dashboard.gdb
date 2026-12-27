# Exercise the actual app entry, user stack and exception return with a
# synthetic live panel. The companion and physical USB are not involved.
set $deck = (unsigned int*)&deck_state
set $shell = (unsigned int*)&event_state
set $shell[5] = 0x20000000
set $deck[0] = 1
set $deck[1] = *(unsigned int*)$timer
set $deck[2] = 1
set $deck[7] = 1
set $deck[57] = 0x20555047
set $deck[63] = 2
set $deck[64] = 1
set $deck[67] = 0x28000100
set $deck[68] = 0x00f23259
set $deck[69] = 1
thbreak *dashboard_main
continue
if $pc != (unsigned int)&dashboard_main || ($cpsr & 0xff) != 0x50 || $r0 != (unsigned int)&user_data || $r1 != 320
    echo Dashboard did not receive a private page in interruptible user mode\n
    quit 1
end
fire_tick 0
expect_view 0x20000000
if $deck[71] != 2 || $deck[80] != 0
    echo Preempted dashboard published unfinished output\n
    quit 1
end
expect_view 0x20000000
if $deck[71] != 1 || $deck[80] < 48 || $deck[72] != 0 || *(unsigned int*)($fb + 4*(263*320+298)) != 0x67dab5
    x/20xw $deck+63
    echo Dashboard did not resume and submit its graph\n
    quit 1
end
# Redirect only the guest's next call to the protected read. A real
# permission fault must discard the display list and leave Deck usable.
set $deck[69] = 1
thbreak *dashboard_main
continue
if $pc != (unsigned int)&dashboard_main
    echo Dashboard did not accept a second event\n
    quit 1
end
set $r1 = (unsigned int)&boot_status
set $pc = (unsigned int)&user_probe
expect_view 0x20000000
if $deck[63] != 0 || $deck[72] != 7 || $deck[80] != 0 || *(unsigned int*)&panic_record != 0
    echo Dashboard fault escaped the user boundary\n
    quit 1
end
set $deck[0] = 0
set $shell[5] = 0
