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
thbreak *app_main
continue
if $pc != (unsigned int)&app_main || ($cpsr & 0xff) != 0x50 || $r0 != (unsigned int)&user_data || $r1 != 320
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
thbreak *app_main
continue
if $pc != (unsigned int)&app_main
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
# Publish a different first instruction through the production EP0
# handler. Its undefined instruction must fault and restore the old map.
python
import zlib
image = open("dashboard.app", "rb").read()
def publish_app(data):
    import struct
    ram = gdb.selected_inferior()
    ram.write_memory(int(gdb.parse_and_eval("(unsigned int)&transfer_banks")), data)
    ram.write_memory(int(gdb.parse_and_eval("(unsigned int)&transfer_state")),
                     struct.pack("<4I", 0, 1, len(data), zlib.crc32(data)))
end
define start_app
    set {unsigned int}$state = 1
    set {unsigned int}&diagnostics = 1
    set {unsigned int}$rx = 0x00017a40
    set {unsigned int}($rx + 4) = 0x4150
    set {unsigned int}($usbbase + 0x14) = 0x80000
    set {unsigned int}($usbbase + 0xb08) = 8
    thbreak *app_main
    continue
    if $pc != (unsigned int)&app_main || $deck[76] != 1 || *(unsigned int*)($r0 + 20) != 0
        echo Expected a fresh user call for the new app\n
        quit 1
    end
    ack
    expect_view 0x20000000
end
python publish_app(image[:32] + bytes.fromhex("f000f0e7") + image[36:])
start_app
if $deck[76] != 4 || $deck[80] != 0 || *(unsigned int*)&panic_record != 0
    x/18xw $deck+63
    echo Failed trial escaped user mode or published output\n
    quit 1
end
if *(unsigned int*)&app_main == 0xe7f000f0
    echo Original program mapping was not restored\n
    quit 1
end
python publish_app(image)
start_app
if $deck[73] != 2 || $deck[76] != 2 || $deck[80] == 0
    echo App replacement did not publish its first frame\n
    quit 1
end
set {unsigned int}$state = 0xffffffff
set $deck[0] = 0
set $shell[5] = 0
