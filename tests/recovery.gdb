# Leave a valid FIT in RAM as if the previous kernel hung. Booting it would
# prevent the host from replacing it. Mark the far end and guard both edges.
set $base = 0x09000000
set $limit = 0x0a000000
if *(unsigned int*)$base != 0xedfe0dd0
    echo Expected a staged FIT\n
    quit 1
end
set {unsigned int}($base - 4) = 0xcafebabe
set {unsigned int}($limit - 4) = 0xdeadbeef
set {unsigned int}$limit = 0xcafebabe
hbreak *0x08010000
source tests/dfu.gdb
if *(unsigned int*)$base != 0 || *(unsigned int*)($limit - 4) != 0
    echo Stale data left in the download window\n
    quit 1
end
if *(unsigned int*)($base - 4) != 0xcafebabe || *(unsigned int*)$limit != 0xcafebabe
    echo Download window boundary overwritten\n
    quit 1
end

# GDB supplies the USB events. U-Boot owns the DFU buffers, RAM writes,
# retry loop, FIT validation and jump to the kernel.
set $poll = (unsigned int)&g_dnl_detach + $offset
set $detach = (void (*)())((unsigned int)&g_dnl_trigger_detach + $offset)
set $write = (int (*)(struct dfu_entity*, void*, int, int))((unsigned int)&dfu_write + $offset)
set $flush = (int (*)(struct dfu_entity*, void*, int, int))((unsigned int)&dfu_flush + $offset)
# A separate scratch window keeps the source clear of the 16 MiB target.
restore build/bloodpod.itb binary 0x0d000000
define send_fit
    if $pc != $poll
        echo Expected U-Boot to wait for a transfer\n
        quit 1
    end
    set $pos = 0
    set $block = 0
    while $pos < $arg0
        set $size = $arg0 - $pos
        if $size > 1024
            set $size = 1024
        end
        if $write($alt, 0x0d000000 + $pos, $size, $block) != 0
            echo DFU write failed\n
            quit 1
        end
        set $pos = $pos + $size
        set $block = $block + 1
    end
    if $flush($alt, 0, 0, $block) != 0
        echo DFU flush failed\n
        quit 1
    end
    # DWC2 interrupt status is write-one-to-clear. Model detach without reset.
    set {unsigned int}0x38400014 = 0
    call $detach()
    # No timeouts in the fixed 10,000-poll drain. Avoid a debugger round
    # trip for every clock read, then resume ticking before teardown.
    disable $timer_watch
    thbreak *((unsigned int)&g_dnl_unregister + $offset)
    continue
    enable $timer_watch
end

# A truncated header must lead back to an empty download window.
thbreak *$poll
continue
send_fit 8
if *(unsigned int*)$base != 0xedfe0dd0
    echo Truncated header never reached RAM\n
    quit 1
end
thbreak *$usb
continue
check_dfu
if *(unsigned int*)$base != 0
    echo Incomplete download survived retry\n
    quit 1
end
thbreak *$poll
continue
send_fit $fit_size
dump binary memory build/uboot/recovery/received.itb $base ($base + $fit_size)
thbreak *$usb
continue
symbol-file build/bloodpod.elf
