# Flat RAM has no FMSS. Emulate hardware completions and two distinct
# replies, and inspect every control/command store on the real ARM path.
set $fm = 0x38a00000
set $gate = (unsigned int*)0x3c500048
set $saved_gate = *$gate
set $report = (unsigned int*)$tx
set *$gate = 0x10000200
set {unsigned int}$fm = 0x1234
setup 0x42506cc0 0x204944 32
if $report[0] != 1 || *$gate != 0x10000200 || *(unsigned int*)$fm != 0x1234
    echo Probe claimed an active controller\n
    quit 1
end
ack
check_frame

set *$gate = 0x10000220
set {unsigned int}($fm + 0xc6c) = 0x10
set $commands = 0
set $selects = 0
set $stuck = 0
hbreak *n72_write32 if $r0 >= $fm && $r0 < $fm + 4096
set $flash_write = $bpnum
commands
    silent
    if (*$gate & 0x220) || ($r0 == $fm && ($r1 & 0x800)) || ($r0 == $fm + 0xc00 && $r1 != 8 && $r1 != 0x80000)
        echo Unsafe FMSS access\n
        quit 1
    end
    if $r0 == $fm + 8
        if $r1 != 0xff && $r1 != 0x90
            echo Unexpected NAND command\n
            quit 1
        end
        set $commands = ($commands << 8) | $r1
        set $selects = ($selects << 4) | (*(unsigned int*)$fm & 0x1ff)
    end
    continue
end
hbreak *n72_read32 if $r0 >= $fm && $r0 < $fm + 4096
set $flash_read = $bpnum
commands
    silent
    if *$gate & 0x220
        echo Gated FMSS read\n
        quit 1
    end
    if $r0 == $fm + 4
        set {unsigned int}$r0 = 0x40000000
    end
    if $r0 == $fm + 0x48
        set {unsigned int}$r0 = $stuck ? 0 : 14
    end
    if $r0 == $fm + 0x40
        set {unsigned int}$r0 = 0
    end
    if $r0 == $fm + 0x60 || $r0 == $fm + 0x64
        set {unsigned int}$r0 = (*(unsigned int*)$fm & 0xff) + $r0 - $fm
    end
    continue
end

define probe_nand
    set {unsigned int}$rx = 0x42506cc0
    set {unsigned int}($rx + 4) = 0x204944
    set {unsigned int}($usbbase + 0x14) = 0x80000
    set {unsigned int}($usbbase + 0xb08) = 8
end
probe_nand
continue
if $pc != (unsigned int)&poll_timer || $commands != 0xff90ff90 || $selects != 0x3355 || $report[0] != 0 || $report[1] != 1 || *$gate != 0x10000220 || *(unsigned int*)$fm != 0x77001
    echo NAND probe failed to read both chips and release them\n
    quit 1
end
if $report[4] != 0x63 || $report[5] != 0x67 || $report[6] != 0x65 || $report[7] != 0x69
    echo Wrong NAND ID order\n
    quit 1
end
ack
check_frame
set $stuck = 1
set $commands = 0
probe_nand
continue
disable $flash_read
disable $flash_write
if $pc != (unsigned int)&poll_timer || $commands != 0xff || $report[0] != 7 || $report[1] != 0 || $report[4] != 0 || $report[6] != 0 || *$gate != 0x10000220 || *(unsigned int*)$fm != 0x77001
    echo NAND timeout reused stale data or failed cleanup\n
    quit 1
end
set *$gate = $saved_gate
ack
check_frame

# An unprovisioned kernel must reject the page request before touching FMSS.
set {unsigned int}$fm = 0x1234
setup 0xffff6dc0 0x404e1f 64
if $report[0] != 14 || *$gate != $saved_gate || *(unsigned int*)$fm != 0x1234
    echo Missing firmware failed to block NAND page access\n
    quit 1
end
ack
check_frame

# The translation scan has the same private firmware requirement.
setup 0x6ec0 0x40504d 64
if $report[0] != 14 || *$gate != $saved_gate || *(unsigned int*)$fm != 0x1234
    echo Missing firmware failed to block translation\n
    quit 1
end
ack
check_frame
