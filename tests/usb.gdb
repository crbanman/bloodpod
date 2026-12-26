# QEMU has flat RAM at the DWC2 registers. Inject endpoint events and inspect
# the DMA buffers and watchdog request. No real bus or PHY is simulated.
set $r9 = 0
set $usbbase = 0x38400000
set $rx = (unsigned int)&usb_rx
set $tx = (unsigned int)&usb_tx
set $state = (unsigned int)&usb_state
set {unsigned int}$state = 1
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
setup 0x42505340 0x7253 0
usb_reset
ack
check_frame
setup 0x00010900 0 0
ack
check_frame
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
