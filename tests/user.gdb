# Start from a real foreground screen and use the configured EP0 path.
set $job = (unsigned int*)&user_report
set $ctx = (unsigned int*)&user_context
set {unsigned int}($s + 4) = 0x80560122
expect_view 0x05000000
lift
expect_view 0x200
set {unsigned int}$state = 1
set {unsigned int}&diagnostics = 1
set {unsigned int}$rx = 0x42505840
set {unsigned int}($rx + 4) = 0x7573
set {unsigned int}($usbbase + 0x14) = 0x80000
set {unsigned int}($usbbase + 0xb08) = 8
thbreak *user_progress if $r0 == 17
continue
if $pc != (unsigned int)&user_progress || ($cpsr & 0xff) != 0x50 || $job[0] != 1
    echo Did not reach the built-in loop in interruptible user mode\n
    quit 1
end
set $usp = (unsigned int)$sp
set $ulr = $lr
if $usp >= (unsigned int)&user_stack_top || $usp < (unsigned int)&user_data + 8 || $usp & 7
    echo Invalid user stack\n
    quit 1
end
ack
fire_tick 0
check_frame
if $job[1] != 1 || $job[2] < 16 || $ctx[13] != $usp || $ctx[14] != $ulr || ($ctx[16] & 0xff) != 0x50 || *(unsigned int*)($queue + 4) != 1
    x/17xw $ctx
    echo Missing preempted user context or timer event\n
    quit 1
end
thbreak *user_probe
continue
if $pc != (unsigned int)&user_probe || $sp != (unsigned int)&user_stack_top || ($cpsr & 31) != 16 || *(unsigned int*)($queue + 4) != 0
    echo User did not resume after the foreground drained the tick\n
    quit 1
end
expect_view 0
if $job[0] != 2 || $job[3] != 7 || $job[4] != (unsigned int)&user_probe || $job[5] != (unsigned int)&boot_status || ($job[6] & 0xc0f) != 15
    x/7xw $job
    echo Wrong protected read or fault syndrome\n
    quit 1
end
if *(unsigned int*)&panic_record != 0 || *(unsigned int*)&user_active != 0 || ($cpsr & 0xdf) != 0xd3
    echo User fault corrupted the kernel continuation\n
    quit 1
end
dump binary memory user-home.xrgb $fb $end
# A second launch must clear the scratch page and discard the old fault.
# Deliver an unexpected SVC with an unusable user stack.
set {unsigned int}($usbbase + 0x14) = 0x80000
thbreak *user_main
continue
if $pc != (unsigned int)&user_main || $job[1] != 0 || $job[3] != 0 || *(unsigned int*)&user_data != 0 || *(unsigned int*)((unsigned int)&user_data + 4) != 0
    echo Reused user context on relaunch\n
    quit 1
end
ack
set $sp = 0
set $pc = (unsigned int)&unexpected_exit
expect_view 0
if $job[0] != 5 || $job[3] != 5 || *(unsigned int*)&panic_record != 0
    echo Unexpected user SVC did not return to the shell\n
    quit 1
end
set {unsigned int}$state = 0xffffffff
