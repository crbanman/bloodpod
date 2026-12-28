# QEMU has flat RAM here. Reject a partial gate, stale bus data and a
# reset bit that never clears, even with the simulated timer stopped.
set $gpu_gate = (unsigned int*)0x3c500068
set $gpu_saved = *$gpu_gate
set $wrap_reset = (unsigned int*)0x3940000c
set $gpu_reply = (unsigned int*)$tx
set *$wrap_reset = 0x55
set *$gpu_gate = 0x11f
setup 0x42507ec0 0x2c0000 44
if $gpu_reply[0] != 1 || *$gpu_gate != 0x11f || *$wrap_reset != 0x55
    echo Claimed an active GPU\n
    quit 1
end
ack
check_frame
set *$gpu_gate = 0x1ff
set {unsigned int}0x3b000104 = 0xff
set {unsigned int}0x3b000100 = 0xff
setup 0x42507ec0 0x2c0000 44
if $gpu_reply[0] != 3 || *$gpu_gate != 0x1ff || *$wrap_reset != 0x55
    echo Reset GPU with mismatched IDs\n
    quit 1
end
ack
check_frame
set {unsigned int}0x3b000100 = 0xffff
set {unsigned int}0x3b000080 = 0x55
setup 0x42507ec0 0x2c0000 44
if $gpu_reply[0] != 4 || *$gpu_gate != 0x1ff || *$wrap_reset != 1 || *(unsigned int*)0x3b000080 != 0x55
    echo GPU wrapper timeout failed cleanup\n
    quit 1
end
ack
check_frame

# Emulate both a bad copy and a successful copy. DONE alone cannot
# establish that the engine wrote the right surface.
define check_mbx_copy
set {unsigned int}0x3b000640 = 0x12345678
thbreak *n72_read32 if $r0 == 0x3940000c
set {unsigned int}$rx = 0x42507ec0
set {unsigned int}($rx + 4) = 0x2c0000
set {unsigned int}($usbbase + 0x14) = 0x80000
set {unsigned int}($usbbase + 0xb08) = 8
continue
if $pc != (unsigned int)&n72_read32 || *$gpu_gate != 0x11f || *$wrap_reset != 1
    echo GPU reset without all three clocks\n
    quit 1
end
set *$wrap_reset = 0
thbreak *n72_drain
continue
set $scratch = (unsigned int)&mbx_scratch
if $pc != (unsigned int)&n72_drain || ($scratch & 4095) || *(unsigned int*)($scratch+4) != $scratch+8192 || *(unsigned int*)($scratch+8) != $scratch+12288
    echo Wrong GPU page table\n
    quit 1
end
thbreak *n72_read32 if $r0 == 0x3b001020
continue
if $pc != (unsigned int)&n72_read32 || *(unsigned int*)0x3b001000 != $scratch || *(unsigned int*)0x3b00101c != $scratch+4096 || *(unsigned int*)0x3b001020 != 1
    echo Missing GPU translation setup\n
    quit 1
end
set {unsigned int}0x3b001020 = 0x10001
set $gpu_status = (unsigned int*)0x3b00012c
set *$gpu_status = 0
set {unsigned int}0x3ba00000 = 0
thbreak *n72_read32 if $r0 == 0x3b00012c && *(unsigned int*)0x3ba00000 == 0xf0000000
continue
if $pc != (unsigned int)&n72_read32 || *$gpu_gate != 0x11f || *(unsigned int*)0x3b000134 != 0xffff || *(unsigned int*)0x3b000130 != 0x400
    echo Missing MBX batch or event clear\n
    quit 1
end
python
import struct
ram = gdb.selected_inferior()
base = int(gdb.parse_and_eval("$scratch"))
assert struct.unpack("<2048I", ram.read_memory(base, 8192)) == (0xbad43210, base+8192, base+12288) + (0xbad43210,)*2045
fifo = struct.unpack("<16I", ram.read_memory(0x3ba00000, 64))
assert fifo[1:5] == (8192, 0x94060080, 4096, 0x30000000) and fifo[9] == 0x100010
for row in range(16):
    ram.write_memory(base+12288+128*row, ram.read_memory(base+8192+128*row, 64))
end
if $arg0 == 10
    set {unsigned int}($scratch+12288+15*128+15*4) = 0
end
set *$gpu_status = 0x400
thbreak *n72_read32 if $r0 == 0x3b00012c
continue
if $pc != (unsigned int)&n72_read32 || *(unsigned int*)0x3b000134 != 0x400
    echo Missing MBX 2D acknowledgement\n
    quit 1
end
set *$gpu_status = 0
thbreak *n72_write32 if $r0 == 0x3940000c
continue
if $pc != (unsigned int)&n72_write32 || $r1 != 1
    echo Missing MBX shutdown reset\n
    quit 1
end
stepi
set *$wrap_reset = 0
check_frame
if $gpu_reply[8] || $gpu_reply[9] != 0x400 || $gpu_reply[10] || *(unsigned int*)($usbbase + 0x910) != 0x80000 + 44 || *(unsigned int*)0x3b000130
    echo Missing MBX completion transition\n
    quit 1
end
if $gpu_reply[0] != $arg0 || $gpu_reply[1] != 0x1ff || $gpu_reply[2] != 0x11f || $gpu_reply[3] != 0x1ff || *$gpu_gate != 0x1ff || $gpu_reply[6] != 0x12345678 || *(unsigned int*)0x3b000080 != 0
    echo GPU probe failed to complete and restore its gates\n
    quit 1
end
ack
check_frame
end
check_mbx_copy 10
check_mbx_copy 0
source ../tests/triangle.gdb
set *$gpu_gate = $gpu_saved
