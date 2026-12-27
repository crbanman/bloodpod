# All N72 registers are RAM. Drive the ARM1176 IRQ pin through QTest.
set $vic = 0x38e00000
set $latch = 0x3c700118
set $tick = 0x3c7000c0
set $stats = (unsigned int)&timer_stats
set $queue = (unsigned int)&event_queue
if *(unsigned int*)$stats != 2 || *(unsigned int*)($tick + 4) != 0
    echo Timer timeout did not fall back to polling\n
    quit 1
end
python
import socket
pin = socket.socket(socket.AF_UNIX)
pin.settimeout(2)
pin.connect("smoke.irq")
def irq(level):
    pin.sendall(f"set_irq_in /machine/unattached/device[0] unnamed-gpio-in 0 {level}\n".encode())
    assert pin.recv(128).strip() == b"OK"
end
set {unsigned int}$blob = 0
reenter
hbreak *timer_probe
hbreak *irq_entry
hbreak *n72_write32 if $r0 == $latch && ($cpsr & 31) == 18
set $ack_break = $bpnum
hbreak *wait_tick
define fire_tick
    set {unsigned int}$vic = 128
    set {unsigned int}$latch = 0x10001
    python irq(1)
    continue
    if $pc != (unsigned int)&irq_entry || ($cpsr & 0xdf) != 0xd2 || $sp != (unsigned int)&irq_stack_top
        echo Expected masked IRQ on its own stack\n
        quit 1
    end
    continue
    if $pc != (unsigned int)&n72_write32 || $r1 != 0x10000 || ((unsigned int)$sp & 7) != 0
        echo Wrong timer acknowledgement or IRQ stack alignment\n
        quit 1
    end
    if $arg0 == 0
        set {unsigned int}$vic = 0
        python irq(0)
    end
end
set $i = 0
while $i < 2
    continue
    if $pc != (unsigned int)&timer_probe || *(unsigned int*)($tick + 4) != 1 || *(unsigned int*)($tick + 8) != 1000
        echo Timer not armed for probe\n
        quit 1
    end
    fire_tick 0
    set $i = $i + 1
end
continue
if $pc != (unsigned int)&paint || *(unsigned int*)$stats != 1
    echo IRQ probe failed to enable idle\n
    quit 1
end
if *(unsigned int*)($queue + 4) != 0
    echo Probe interrupt posted a runtime event\n
    quit 1
end
set $start_time = *(unsigned int*)$timer
check_frame
continue
if $pc != (unsigned int)&wait_tick || ($cpsr & 0xdf) != 0xd3
    echo WFI must run in masked supervisor mode\n
    quit 1
end
fire_tick 0
check_frame
if *(unsigned int*)($stats + 4) != 3 || *(unsigned int*)($stats + 8) != 1 || ($cpsr & 0xdf) != 0xd3
    echo Failed to resume polling after WFI\n
    quit 1
end
# The IRQ only enqueues. Advance Timer F after exception return, then
# check that the foreground drains the tick using the latest sample.
if *(unsigned int*)($queue + 4) != 1 || *(unsigned int*)($queue + 8) != 1
    echo Missing queued timer event\n
    quit 1
end
set {unsigned int}$timer = $start_time + 0x80000
continue
if $pc != (unsigned int)&paint || $r2 != 1 || *(unsigned int*)$sp != *(unsigned int*)$timer || *(unsigned int*)($queue + 4) != 0
    echo Timer event was not dispatched before paint\n
    quit 1
end
check_frame
source ../tests/user.gdb
source ../tests/dashboard.gdb
# A confirmed dark panel can use the idle period. Supply the gates from
# the test board and verify the full CLKCON0 word across masked waits.
set $clk = (unsigned int*)0x3c500000
set $idle = (unsigned int*)&idle_stats
set $light = (unsigned int*)&backlight_state
set $bat = (unsigned int*)&battery_state
set $clk[0] = 0x1000
set $clk[18] = 0x31efb
set $clk[19] = 0xe023edc7
set $clk[26] = 0x1ff
set $clk[27] = 0x2df700
set $light[0] = 96
set $light[1] = 24
set $light[2] = 2
set $light[3] = 0
set $light[8] = 0x200
set $light[4] = *(unsigned int*)$timer - 60000000
set $light[5] = *(unsigned int*)$timer
set $bat[6] = *(unsigned int*)$timer
continue
if $pc != (unsigned int)&timer_probe || *(unsigned int*)($tick + 8) != 8000
    echo Expected bounded timer probe on first sleep\n
    quit 1
end
set {unsigned int}$vic = 128
continue
if $pc != (unsigned int)&wait_tick || $clk[0] != 0x1000
    echo First slow tick must keep the normal divider\n
    quit 1
end
fire_tick 0
check_frame
continue
if $pc != (unsigned int)&wait_tick || $clk[0] != 0x1004 || ($cpsr & 0x80) == 0
    echo Failed to slow the idle clock with IRQs masked\n
    quit 1
end
set $prior = $idle[0]
set {unsigned int}$timer = *(unsigned int*)$timer + 8000
fire_tick 0
if $clk[0] != 0x1000 || $idle[9] != 1 || $idle[0] - $prior != 8000 || $idle[10] != 0
    echo Failed to restore the clock before timer acknowledgement\n
    quit 1
end
check_frame
set $light[2] = 0
set $light[4] = *(unsigned int*)$timer
set $light[5] = *(unsigned int*)$timer
continue
if $pc != (unsigned int)&wait_tick || *(unsigned int*)($tick + 8) != 1000 || $clk[0] != 0x1000
    echo Missing full-speed idle wait on wake\n
    quit 1
end
# After a long foreground turn the next compare can coincide with the
# first acknowledgement. Release the level only at the second clear.
fire_tick 1
continue
if $pc != (unsigned int)&n72_write32 || $r1 != 0x10000 || *(unsigned int*)($tick + 4) != 1
    echo A second compare stopped the running timer\n
    quit 1
end
set {unsigned int}$vic = 0
python irq(0)
check_frame
if *(unsigned int*)$stats != 1 || *(unsigned int*)($queue + 4) != 1
    echo Expected one coalesced event and IRQ idle\n
    quit 1
end
continue
if $pc != (unsigned int)&wait_tick
    echo Missing idle wait after a second compare\n
    quit 1
end
# Hold the level through acknowledgement. Return masked and keep polling
# instead of reentering the vector or going back to sleep.
fire_tick 1
disable $ack_break
check_frame
if *(unsigned int*)$stats != 5 || *(unsigned int*)($tick + 4) != 0 || *(unsigned int*)($vic + 0x14) != 128
    echo Stuck interrupt was not disabled\n
    quit 1
end
if *(unsigned int*)($queue + 4) != 0
    echo Stuck interrupt queued a tick\n
    quit 1
end
check_frame
python irq(0)
python pin.close()
