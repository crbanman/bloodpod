# QEMU has flat RAM at the DWC2 registers. Inject endpoint events and inspect
# the DMA buffers and watchdog request. No real bus or PHY is simulated.
set $r9 = 0
set $usbbase = 0x38400000
set $rx = (unsigned int)&usb_rx
set $tx = (unsigned int)&usb_tx
set $state = (unsigned int)&usb_state
# Missing core and a stuck soft reset must both leave polling disabled.
if *(unsigned int*)$state != 0xffffffff
    echo USB started without a matching controller\n
    quit 1
end
set {unsigned int}($usbbase + 0x40) = 0x4f540000
set {unsigned int}0x3c500048 = 0xffffffff
set {unsigned int}0x3c50004c = 0xffffffff
set {unsigned int}($usbbase + 0xe00) = 0xffffffff
set {unsigned int}$state = 0
check_frame
if *(unsigned int*)$state != 0xffffffff || *(unsigned int*)($usbbase + 0x10) != 1
    echo Stalled USB reset failed to return to the button loop\n
    quit 1
end
if *(unsigned int*)0x3c500048 != 0xfffffffb || *(unsigned int*)0x3c50004c != 0xfffffff7 || *(unsigned int*)($usbbase + 0xe00) != 0xfffffff0
    echo USB clock gates changed unrelated bits\n
    quit 1
end

# Let each reset/flush complete on its first read.
set $commands = 0
hbreak *n72_read32 if $r0 == $usbbase + 0x10
set $reset_break = $bpnum
commands
    silent
    set $commands = ($commands << 12) | *(unsigned int*)$r0
    set {unsigned int}$r0 = 0
    continue
end
set {unsigned int}$state = 0
continue
disable $reset_break
if $pc != (unsigned int)&poll_timer || $commands != ((1 << 24) | (0x10 << 12) | 0x420) || *(unsigned int*)$state != 1 || *(unsigned int*)($usbbase + 8) != 0x27 || *(unsigned int*)($usbbase + 0x804) != 0
    echo Incorrect USB reset, FIFO flush or connect sequence\n
    quit 1
end
set {unsigned int}$wdt = 0
define usb_reset
    set {unsigned int}($usbbase + 0x14) = 0x1000
    check_frame
    if *(unsigned int*)($usbbase + 0xb14) != $rx || *(unsigned int*)$state != 1
        echo Missing SETUP buffer after USB reset\n
        quit 1
    end
end
define setup
    set {unsigned int}$rx = $arg0
    set {unsigned int}($rx + 4) = $arg1
    set {unsigned int}($usbbase + 0x14) = 0x80000
    set {unsigned int}($usbbase + 0xb08) = 8
    check_frame
    if *(unsigned int*)($usbbase + 0x914) != $tx || *(unsigned int*)($usbbase + 0x910) != 0x80000 + $arg2
        echo Wrong control IN buffer or packet length\n
        quit 1
    end
end
define ack
    set {unsigned int}($usbbase + 0x14) = 0x40000
    set {unsigned int}($usbbase + 0x908) = 1
end
usb_reset
setup 0x01000680 0x400000 18
if *(unsigned int*)($tx + 8) != 0x00011209
    echo Unexpected device descriptor\n
    quit 1
end
ack
check_frame
setup 0x00050500 0 0
if *(unsigned int*)($usbbase + 0x800) != 0x40050
    echo Wrong device address\n
    quit 1
end
ack
check_frame
setup 0x00010900 0 0
ack
check_frame
source ../tests/transfer.gdb
setup 0x425057c0 0x380000 56
set $mem = (unsigned int*)$tx
if $mem[0] != 128 * 1024 * 1024 || $mem[1] != 11 * 1024 * 1024 || $mem[2] != $end - $fb || $mem[3] != 4096
    echo Wrong RAM, kernel or scanout size\n
    quit 1
end
set $reserved = $mem[4] + $mem[5] + $mem[6] + 3 * $mem[7] + $mem[8] + $mem[10] + $mem[12]
if $mem[4] != (unsigned int)&touch_image + 4 - (unsigned int)&_start || $reserved != (unsigned int)&image_end - (unsigned int)&_start + (unsigned int)&stack_top - (unsigned int)&bss_start
    echo Kernel accounting missed or double-counted a reservation\n
    quit 1
end
if $mem[9] != 0 || $mem[11] != 0 || $mem[13] == 0 || $mem[13] >= $mem[12]
    echo Wrong stack peaks after polling without interrupts\n
    quit 1
end
ack
check_frame
# Touch the lowest usable IRQ word and leave the adjacent guard intact.
set {unsigned int}((unsigned int)&irq_guard + $mem[7]) = 0
setup 0x425057c0 0x380000 56
if $mem[11] != 4096 || $mem[11] != $mem[10] || $mem[9] != 0
    echo Exactly full IRQ stack misreported\n
    quit 1
end
ack
check_frame
setup 0x425057c0 0x2c0001 44
set $pool_used = $mem[1]
if $mem[0] != 111 * 1024 * 1024 || $mem[1] == 0 || $mem[2] < $mem[1] || $mem[4] != 0x08400000 || $mem[5] != 28 * 1024 * 1024 || $mem[6] != 0x0a800000 || $mem[7] != 83 * 1024 * 1024
    echo Wrong physical pool layout report\n
    quit 1
end
if $mem[8] != (unsigned int)&dma_start - (unsigned int)&bss_start || $mem[9] != (unsigned int)&user_data - (unsigned int)&dma_start || $mem[10] != *(unsigned int*)&vfp_id || ($mem[10] & 0xff000000) != 0x41000000
    echo Wrong cached BSS, uncached DMA or VFP11 FPSID report\n
    quit 1
end
ack
check_frame
setup 0x425057c0 0x180002 24
if $mem[0] != 1 || $mem[1] < 0x08400000 || $mem[1] >= 0x0a000000 || $mem[2] < 0x0a800000 || $mem[2] >= 0x0fb00000 || ($mem[3] & 0x3fff) != 0 || ($mem[4] & 0xfffff) != 0 || $mem[5] != $pool_used
    echo Physical pool live probe failed\n
    quit 1
end
ack
check_frame
# A malformed length reply schedules a 2.5 ms retry. Leave data-ready
# asserted and complete a control transfer while SPI is deferred.
set {unsigned int}$s = 19
set {unsigned int}&packet = 0
set {unsigned int}0x3cf00144 = 0
set $r9 = 2
check_frame
set {unsigned int}$timer = *(unsigned int*)$timer + 2499
setup 0x425054c0 0x140000 20
if *(unsigned int*)$tx != *(unsigned int*)$timer || *(unsigned int*)($tx + 4) != 2 || *(unsigned int*)($tx + 8) != 0
    echo Missing timer fallback status\n
    quit 1
end
if $r5 != 4 || $r9 != 1 || *(unsigned int*)$s != 18
    echo Touch retried before its deadline\n
    quit 1
end
ack
set {unsigned int}$timer = *(unsigned int*)$timer + 1
check_frame
if $r5 != 8
    echo Touch was not released at its deadline\n
    quit 1
end
set {unsigned int}0x3cf00144 = 32
check_frame
if $r5 != 0 || *(unsigned int*)$s != 18
    echo Touch resumed twice or ignored data-ready\n
    quit 1
end
setup 0x425051c0 0x200000 32
if *(unsigned int*)$tx != 0x444f5042 || *(unsigned int*)($tx + 24) != 1
    echo Missing diagnostic signature or synthetic touch count\n
    quit 1
end
ack
check_frame
setup 0x000252c0 0x300000 48
if *(unsigned int*)($tx + 8) != 6 || *(unsigned int*)($tx + 12) != 0x41020000
    echo Missing SPI timeout record\n
    quit 1
end
ack
check_frame
setup 0x000352c0 0x300000 48
if *(unsigned int*)$tx != 3 || (*(unsigned int*)($tx + 8) & 255) != 4 || *(unsigned int*)($tx + 32) != 0x52eb
    echo Wrong touch record\n
    quit 1
end
ack
check_frame
# Snapshot the actual console, change a live pixel and re-read its packet.
set $shot = (unsigned int)&snapshot
dump binary memory screen.xrgb $fb $end
setup 0x425055c0 0x100000 16
set $runs = *(unsigned int*)($tx + 12)
if *(unsigned int*)$tx != 0x31535042 || *(unsigned int*)($tx + 8) != 1 || $runs < 16 || $runs > 320 * 480
    echo Invalid screenshot header\n
    quit 1
end
dump binary memory screen.bin $tx ($tx + 16)
append binary memory screen.bin ($shot+8) ($shot + 8 + 4 * $runs)
ack
check_frame
set $pixel = *(unsigned int*)$fb
set {unsigned int}$fb = 0xff00ff
setup 0x000156c0 0x400000 64
if *(unsigned int*)$tx != (0xff000000 | $pixel) || *(unsigned int*)($tx + 60) != *(unsigned int*)($shot + 68)
    echo Screenshot packet changed after capture\n
    quit 1
end
set {unsigned int}$fb = $pixel
ack
check_frame
setup 0x42505340 0x7253 0
usb_reset
if *(unsigned int*)($shot + 4) != 0
    echo USB reset retained an active snapshot\n
    quit 1
end
ack
check_frame
setup 0x00010900 0 0
ack
check_frame

# USB control messages enter the same foreground router as physical input.
define drive_view
    set {unsigned int}$rx = $arg0
    set {unsigned int}($rx + 4) = $arg1
    set {unsigned int}($usbbase + 0x14) = 0x80000
    set {unsigned int}($usbbase + 0xb08) = 8
    expect_view $arg2
    ack
    check_frame
end
drive_view 0x00085c40 0 0x108
drive_view 0x42505d40 0 0
drive_view 0x00565a40 290 0x05000000
# A bus reset while touching System must cancel the tap.
set {unsigned int}($usbbase + 0x14) = 0x1000
expect_view 0
setup 0x00010900 0 0
ack
check_frame
drive_view 0x00565a40 290 0x05000000
drive_view 0x42505d40 0 0x200
setup 0x42505fc0 0xc0000 12
if *(unsigned int*)$tx != 0 || *(unsigned int*)($tx + 4) != 0 || *(unsigned int*)($tx + 8) != 0x200
    echo Wrong USB input state after opening System\n
    quit 1
end
ack
check_frame

source ../tests/display.gdb
source ../tests/audio.gdb
source ../tests/mbx.gdb
source ../tests/storage.gdb

setup 0x42505340 0x7253 0
if *(unsigned int*)$wdt != 0
    echo Early restart before USB acknowledgement\n
    quit 1
end
ack
continue
if $pc != (unsigned int)&halt || *(unsigned int*)$wdt != 0x100000 || *(unsigned int*)&boot_status != 4
    echo Host restart did not reach the watchdog\n
    quit 1
end
