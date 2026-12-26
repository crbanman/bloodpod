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
# Hold the level through acknowledgement. Return masked and keep polling
# instead of reentering the vector or going back to sleep.
continue
if $pc != (unsigned int)&wait_tick
    echo Missing second idle wait\n
    quit 1
end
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
