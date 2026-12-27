# The ordinary image must have the driver disabled. Supply a synthetic length
# and let a stalled SPI transfer return control to the button loop.
set $blob = (unsigned int)&touch_image
if *(unsigned int*)$blob != 0
    echo Unexpected firmware in the ordinary kernel\n
    quit 1
end
# A bogus RX count must stop a packed upload before byte 17. Exercise the
# actual ARM slice ABI and check that the last transmitted byte zero-extends.
set $spi = 0x3e100000
set $gpio = 0x3cf001e0
set $sp = (unsigned int)&stack_top - 8
set {unsigned int}$sp = 3
set $r0 = (unsigned int)&packet
set $r1 = 1024
set $r2 = $blob + 1028
set $r3 = 17
set {unsigned char}($r2 + 15) = 0xfe
set {unsigned char}($r2 + 16) = 0x55
set $lr = (unsigned int)&halt
set $pc = (unsigned int)&spi_action
hbreak *n72_read32 if $r0 == $spi + 8
set $fifo_break = $bpnum
continue
disable $fifo_break
if $pc != (unsigned int)&n72_read32 || *(unsigned int*)($spi + 0x10) != 0xfe || *(unsigned int*)($spi + 0x34) != 17
    echo Wrong packed firmware byte or FIFO depth\n
    quit 1
end
set {unsigned int}($spi + 8) = 17 << 11
continue
if $pc != (unsigned int)&halt || $r0 != 1 || *(unsigned int*)$spi != 0 || *(unsigned int*)$gpio != 0xa070f
    echo Impossible RX count did not release SPI4\n
    quit 1
end

set {unsigned int}$blob = 48612
# Start 50 ms earlier so the reset deadline coincides with the original
# console timer sample. Use the wait to exercise touch dispatch.
set {unsigned int}$timer = *(unsigned int*)$timer - 50000
set $reset_start = *(unsigned int*)$timer
set $pc = (unsigned int)&_start
continue
check_frame
set $s = (unsigned int)&touch_state
set {unsigned int}0x3c500058 = 0xffffffff
set {unsigned int}0x3c50006c = 0xffffffff
check_frame
if *(unsigned int*)$gpio != 0xa0500 || *(unsigned int*)0x3c500058 != 0xffffffef || *(unsigned int*)0x3c50006c != 0xffefffff
    echo Incorrect SPI4 gate or input configuration\n
    quit 1
end
set {unsigned int}$timer = $reset_start + 50000
check_frame
open_console
if *(unsigned int*)$s != 1 || *(unsigned int*)$timer - $reset_start != 200000 || $r5 != 9
    echo Expected a paint and touch resume at the reset deadline\n
    quit 1
end
expect_view 0x100
if $r9 != 0 || *(unsigned int*)$spi != 0 || *(unsigned int*)$gpio != 0xa070f
    echo SPI timeout failed to release the bus\n
    quit 1
end
dump binary memory timeout.xrgb $fb $end

# Start at the first length query. One byte per poll exercises FIFO refill.
set {unsigned int}$s = 18
set {unsigned int}($s + 12) = 128
set {unsigned int}($s + 16) = 0x1eb
set $r9 = 1
set {unsigned int}0x3cf00144 = 32
check_frame
if *(unsigned int*)$s != 18
    echo Read a frame while data-ready was high\n
    quit 1
end
set {unsigned int}0x3cf00144 = 0
set $index = 0
hbreak *n72_read32 if $r0 == $spi + 8
set $rx_break = $bpnum
commands
    silent
    set {unsigned int}($spi + 8) = 0x800
    set {unsigned int}($spi + 32) = *(unsigned int*)($blob + 4 + 4 * $index)
    set $index = $index + 1
    continue
end
set {unsigned int}($blob + 4) = 0xeb
set {unsigned int}($blob + 8) = 82
set {unsigned int}($blob + 60) = 0x3d
set {unsigned int}($blob + 64) = 1
continue
if $index != 16 || *(unsigned int*)($s) != 19 || *(unsigned int*)($spi + 0x30) != 12
    echo Failed to read synthetic frame length\n
    quit 1
end
set $p = $blob + 68
set {unsigned int}$p = 0xeb
set {unsigned int}($p + 4*2) = 82
set {unsigned int}($p + 4*4) = 0xc3
set {unsigned int}($p + 4*5) = 0x44
set {unsigned int}($p + 4*7) = 24
set {unsigned int}($p + 4*21) = 2
set {unsigned int}($p + 4*22) = 28
set {unsigned int}($p + 4*61) = 0xc4
set {unsigned int}($p + 4*62) = 9
set {unsigned int}($p + 4*63) = 0xa6
set {unsigned int}($p + 4*64) = 14
set {unsigned int}($p + 4*75) = 1
set {unsigned int}($p + 4*77) = 1
set {unsigned int}($p + 4*85) = 0xfd
set {unsigned int}($p + 4*86) = 1
continue
disable $rx_break
expect_view 0x100
if $index != 103 || *(unsigned int*)($s + 4) != 0x80ab00dd || $r9 != 1
    echo Unexpected touch position or bad SPI receive count\n
    quit 1
end
dump binary memory contact.xrgb $fb $end

# Keep data-ready high and inject subsequent reports at the driver boundary.
set {unsigned int}0x3cf00144 = 32
define lift
    # No slot has pressure in this sample.
    set ((unsigned int*)$s)[40] = 0
    set {unsigned int}($s + 4) = 0
    set {unsigned int}$timer = *(unsigned int*)$timer + 60000
end
lift
expect_view 0x100
set {unsigned int}($s + 4) = 0x81100020
expect_view 0x40000100
lift
expect_view 0
dump binary memory home.xrgb $fb $end
set {unsigned int}($s + 4) = 0x80ea0122
expect_view 0x06000000
dump binary memory pressed.xrgb $fb $end
lift
expect_view 0x100
dump binary memory ready.xrgb $fb $end

# Open and dismiss the system prompt without leaving the foreground screen.
set {unsigned int}$wdt = 0
set ((unsigned int*)&event_state)[5] = 0x500
set {unsigned int}($s + 4) = 0x80e000ea
expect_view 0x2500
lift
expect_view 0xd00
set {unsigned int}($s + 4) = 0x804001b8
expect_view 0x1d00
lift
expect_view 0x100
if *(unsigned int*)$wdt != 0
    echo Cancel wrote the watchdog\n
    quit 1
end

# Open System by touch and sample the live clock after a delayed turn.
set {unsigned int}($s + 4) = 0x81100020
expect_view 0x40000100
lift
expect_view 0
set {unsigned int}($s + 4) = 0x80560122
expect_view 0x05000000
lift
expect_view 0x200
source ../tests/battery.gdb
set {unsigned int}$timer = $reset_start + 1200000
expect_view 0x200
dump binary memory system.xrgb $fb $end
# Volume Down stays in System. Use the Home button to return to the launcher.
set {unsigned int}$bank12 = 0
check_frame
set {unsigned int}$timer = *(unsigned int*)$timer + 50000
expect_view 0x202
set {unsigned int}$bank12 = 1
check_frame
set {unsigned int}$timer = *(unsigned int*)$timer + 50000
expect_view 0x200
set {unsigned int}($s + 4) = 0x81100020
expect_view 0x40000200
lift
expect_view 0
open_console
