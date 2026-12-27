set pagination off
set $fb = 0x0fc00000
set $clcd = 0x38900000
if $uboot
    delete breakpoints
    # ARM bootm supplies a big-endian FDT header in RAM through r2.
    if $pc != (unsigned int)&_start || $r0 != 0 || *(unsigned int*)$r2 != 0xedfe0dd0
        echo Invalid U-Boot handoff\n
        quit 1
    end
    dump binary memory loaded.bin $pc ($pc + $kernel_size)
else
    set $timer = 0x3c7000b4
    # The fast path loads the raw kernel and supplies the CLCD window.
    set {unsigned int}$clcd = 1
    set {unsigned int}($clcd + 0x1b10) = 1
    set {unsigned int}($clcd + 0x20) = 0x200700
    set {unsigned int}($clcd + 0x24) = $fb
    set {unsigned int}($clcd + 0x28) = 320
    set {unsigned int}($clcd + 0x2c) = 0
    set {unsigned int}($clcd + 0x30) = 0x014001e0
end
if $pc != (unsigned int)&_start
    echo Kernel loaded at the wrong address\n
    quit 1
end
# Inspect physical sentinels outside the mapped framebuffer. CPU accesses
# still go through the guest MMU.
maintenance packet Qqemu.PhyMemMode:1
thbreak *check_sctlr
continue
set $cold_control = $r0
# Restore the entry contract between synthetic boots. QEMU exposes
# SCTLR read-only to GDB, so use startup's write and prefetch flush.
define reenter
    set $r0 = $cold_control
    set $r1 = 0
    set $pc = (unsigned int)&write_control
    stepi
    stepi
    set $pc = (unsigned int)&_start
end

# Simulate released keys and a stopped watchdog in flat RAM.
set $bank9 = 0x3cf00124
set $bank12 = 0x3cf00184
set $wdt = 0x3c800000
set {unsigned int}$bank9 = 4
set {unsigned int}$bank12 = 1
set {unsigned int}$wdt = 0
set $end = $fb + 320 * 480 * 4
set {unsigned int}($fb - 4) = 0xabcde001
set {unsigned int}$end = 0xabcde002
set {unsigned int}&boot_status = 0xdeadbeef
hbreak *paint
hbreak *halt
hbreak *poll_timer
hbreak *bad_entry
if !$_isvoid($check_fetch)
    source ../tests/fetch.gdb
    disconnect
    quit
end

set {unsigned int}$timer = 0xfff80000
continue
if $pc != (unsigned int)&paint || ($cpsr & 0xe0) != 0xc0
    echo Expected ARM state with IRQ and FIQ masked\n
    quit 1
end
if $sp + 32 != (unsigned int)&stack_top || ((unsigned int)$sp & 7) != 0 || *(unsigned int*)&boot_status != 0
    echo Stack or BSS initialization failed\n
    quit 1
end
set $page = *(unsigned int**)($sp + 4)
if (unsigned int)$page != (unsigned int)&boot_history || *(unsigned int*)($sp + 8) != 272 || *$page != 0 || *(unsigned int*)$sp != 0xfff80000
    echo Invalid initial controls or timer sample\n
    quit 1
end
if *(unsigned int*)($sp + 12) != (unsigned int)&touch_state || *(unsigned int*)($sp + 16) != 10
    echo Missing touch state for screen changes\n
    quit 1
end
if *(unsigned int*)($sp + 20) != (unsigned int)&diagnostics || *(unsigned int*)($sp + 24) != (unsigned int)&DIAG_WORDS || *(unsigned int*)($sp + 28) != 0
    echo Missing diagnostics or nonzero initial uptime\n
    quit 1
end
if $r0 != $fb || $r1 != 320 * 480 || $r2 != 0 || $r3 != 0
    echo Invalid framebuffer pointer, pixel count or initial phase\n
    quit 1
end

define check_frame
    continue
    if $pc != (unsigned int)&poll_timer || $sp != (unsigned int)&stack_top || *(unsigned int*)&boot_status != 0
        echo Kernel failed before timer poll\n
        quit 1
    end
    if *(unsigned int*)($fb - 4) != 0xabcde001 || *(unsigned int*)$end != 0xabcde002
        echo Framebuffer boundary overwritten\n
        quit 1
    end
end
check_frame
dump binary memory frame.xrgb $fb $end

# A stopped or early timer must not trigger another paint.
check_frame
set {unsigned int}$timer = 0xffffffff
check_frame
define check_phase
    set {unsigned int}$timer = $arg0
    continue
    if $pc != (unsigned int)&paint || $r2 != $arg1 || *(unsigned int*)$sp != $arg0
        echo Unexpected marker phase or timer sample\n
        quit 1
    end
    check_frame
end
check_phase 0 1
dump binary memory marker.xrgb $fb $end
check_phase 0x80000 0
# Restore the initial timer sample as well as the blink phase.
check_phase 0xfff00000 1
check_phase 0xfff80000 0
dump binary memory restored.xrgb $fb $end
# Inject portrait samples at the same boundary used by the touch driver.
define expect_view
    continue
    if $pc != (unsigned int)&paint || $r3 != $arg0
        echo Unexpected shell navigation or touch highlight\n
        quit 1
    end
    check_frame
end
define open_console
    set {unsigned int}$timer = *(unsigned int*)$timer + 50000
    check_frame
    set {unsigned int}$timer = *(unsigned int*)$timer + 50000
    set ((unsigned int*)&touch_state)[1] = 0x80ea0122
    expect_view 0x06000000
    set {unsigned int}$timer = *(unsigned int*)$timer + 50000
    set ((unsigned int*)&touch_state)[1] = 2
    expect_view 0x100
end
open_console
set {unsigned int}$timer = 0x80000

# Power + Volume Up must no longer start a reset, even after two seconds.
define check_controls
    set {unsigned int}$timer = 0x80000 + $arg0
    continue
    if $pc != (unsigned int)&paint || $r3 != $arg1 || $sp + 32 != (unsigned int)&stack_top
        echo Unexpected button indicators or stack pointer\n
        quit 1
    end
    if *(unsigned int*)$sp != *(unsigned int*)$timer || **(unsigned int**)($sp + 4) != $arg2 + 1
        echo Wrong sample or previous controls for incremental redraw\n
        quit 1
    end
    check_frame
end
set {unsigned int}$bank9 = 0
set {unsigned int}$bank12 = 5
check_frame
check_controls 50000 0x105 0x100
check_controls 2000000 0x105 0x105
dump binary memory controls.xrgb $fb $end
set {unsigned int}$bank9 = 4
set {unsigned int}$bank12 = 1
check_frame
check_controls 2050000 0x100 0x105

# A held Power opens one page. Advancing and confirming each require
# a separate hold. Only the final debounced release writes the watchdog.
set {unsigned int}$bank12 = 5
check_frame
check_controls 2100000 0x104 0x100
check_controls 4100000 0x504 0x104
set {unsigned int}$bank12 = 1
check_frame
check_controls 4150000 0x500 0x504
dump binary memory power.xrgb $fb $end
set {unsigned int}$bank12 = 5
check_frame
check_controls 4200000 0x504 0x500
check_controls 6200000 0xd04 0x504
set {unsigned int}$bank12 = 1
check_frame
check_controls 6250000 0xd00 0xd04
dump binary memory prompt.xrgb $fb $end
set {unsigned int}$bank12 = 5
check_frame
check_controls 6300000 0xd04 0xd00
check_controls 8300000 0x2d04 0xd04
set {unsigned int}$bank12 = 1
check_frame
set {unsigned int}$timer = 0x80000 + 8349999
check_frame
if *(unsigned int*)$wdt != 0
    echo Early watchdog write\n
    quit 1
end
set {unsigned int}$timer = 0x80000 + 8350000
continue
if $pc != (unsigned int)&halt || *(unsigned int*)&boot_status != 4 || *(unsigned int*)$wdt != 0x100000
    echo Missing watchdog reset request\n
    quit 1
end

# Exercise rejection paths only after checking the original entry state.
set {unsigned int}&boot_status = 0xdeadbeef
reenter
define reject_entry
    continue
    if $pc != (unsigned int)&bad_entry || *(unsigned int*)&boot_status != 0xdeadbeef
        echo Invalid CPU entry reached RAM initialization\n
        quit 1
    end
    set $pc = (unsigned int)&_start
end

# Reject System mode and big-endian data access before touching RAM.
set $svc = $cpsr
set $cpsr = $svc | 0x1f
reject_entry
set $cpsr = $svc | 0x200
reject_entry
set $cpsr = $svc

# QEMU exposes SCTLR read-only to GDB. Inject each flag just after MRC.
define reject_control
    thbreak *check_sctlr
    continue
    if $pc != (unsigned int)&check_sctlr
        echo Missing control register check\n
        quit 1
    end
    set $r0 = $r0 | $arg0
    reject_entry
end
reject_control 1
reject_control 4
reject_control 0x1000

# Re-enter the same image and inject invalid arguments at the ABI boundary.
set $pc = (unsigned int)&_start
continue
set $r1 = 1
continue
if $pc != (unsigned int)&halt || *(unsigned int*)&boot_status != 1
    echo Blood did not reject a short slice\n
    quit 1
end
reenter
continue
set $r0 = 0
continue
if $pc != (unsigned int)&halt || *(unsigned int*)&boot_status != 2
    echo Null slice failed to reach the fatal trap\n
    quit 1
end

if !$uboot
    source ../tests/panic.gdb
end

define reject_display
    set $reg = $clcd + $arg0
    set $saved = *(unsigned int*)$reg
    set {unsigned int}$reg = $saved ^ 1
    reenter
    continue
    if $pc != (unsigned int)&halt || *(unsigned int*)&boot_status != 3 || *(unsigned int*)$fb != 42
        echo Incompatible display was accepted\n
        quit 1
    end
    set {unsigned int}$reg = $saved
end
set {unsigned int}$fb = 42
reject_display 0
reject_display 0x1b10
reject_display 0x20
reject_display 0x24
reject_display 0x28
reject_display 0x2c
reject_display 0x30
# Exercise SPI only with synthetic data, never an actual firmware image.
if !$uboot
    source ../tests/touch.gdb
    source ../tests/usb.gdb
    source ../tests/irq.gdb
end
disconnect
