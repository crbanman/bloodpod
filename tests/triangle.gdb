# Simulate the rasterizer writing the right image, a bad pixel or an overrun.
define check_triangle
set {unsigned int}($shot+4) = 17
set {unsigned int}0x3b000680 = 0
set {unsigned int}$rx = 0x42507ec0
set {unsigned int}($rx + 4) = 0x400001
set {unsigned int}($usbbase + 0x14) = 0x80000
set {unsigned int}($usbbase + 0xb08) = 8
thbreak *n72_read32 if $r0 == 0x3940000c
continue
if *$wrap_reset != 1 || *$gpu_gate != 0x11f || *(unsigned int*)($shot+4) != 0
    echo Bad triangle reset or stale capture\n
    quit 1
end
set *$wrap_reset = 0
thbreak *n72_read32 if $r0 == 0x3b001020
continue
set {unsigned int}0x3b001020 = 0x10001
set $scene = (unsigned int)&mbx_scene
python
scene = int(gdb.parse_and_eval("$scene"))
assert scene % 4096 == 0
assert struct.unpack("<2048I", ram.read_memory(base, 8192)) == (0xbad43210,) + tuple(scene+i*4096 for i in range(1,7)) + (0xbad43210,)*2041
end
thbreak *n72_read32 if $r0 == 0x3b00012c
continue
set *$gpu_status = 0
thbreak *n72_read32 if $r0 == 0x3b00012c
continue
if $pc != (unsigned int)&n72_read32 || *(unsigned int*)0x3b000680 != 1
    echo Missing GPU render start\n
    quit 1
end
set *$gpu_status = 0x4c
python
assert struct.unpack("<3I", ram.read_memory(scene+0x10d4, 12)) == (0x4000002b, 0x40800040, 0xf0000000)
assert struct.unpack("<6f", ram.read_memory(scene+0x1108, 24)) == (32, 8, 8, 56, 56, 56)
assert struct.unpack("<3I", ram.read_memory(scene+0x1138, 12)) == (0xffff4258,)*3
for i in range(32):
    tile = (i%8) | ((i//8)<<8) | ((i==31)<<31)
    assert struct.unpack("<2I", ram.read_memory(scene+0x1400+i*8, 8)) == (tile,0x10d4)
assert struct.unpack("<2I", ram.read_memory(0x3b00065c, 8)) == (0x2000, 64)
assert ram.read_memory(scene+0x2000, 16384).tobytes() == struct.pack("<I",0x13579bdf)*4096
pixels = [0xff4258 if 8 <= y < 56 and abs(x+0.5-32) < (y+0.5-8)/2 else 0x0a0a0a for y in range(64) for x in range(64)]
ram.write_memory(scene+0x2000, struct.pack("<4096I", *pixels))
end
if $arg0 == 14
    set {unsigned int}($scene + 0x2000 + 4*(32*64+31)) = 0
end
if $arg0 == 15
    set {unsigned int}($scene + 0x6000) = 0
end
thbreak *n72_read32 if $r0 == 0x3b00012c
continue
if *(unsigned int*)0x3b000134 != 0x4c
    echo Missing render acknowledgement\n
    quit 1
end
set *$gpu_status = 0
thbreak *n72_write32 if $r0 == 0x3940000c
continue
stepi
set *$wrap_reset = 0
check_frame
if $gpu_reply[0] != $arg0 || *$gpu_gate != 0x1ff || *(unsigned int*)($usbbase + 0x910) != 0x80000 + 64
    echo Invalid triangle result or clock restore\n
    quit 1
end
if $arg0 == 0
    if $gpu_reply[11] || !$gpu_reply[12] || $gpu_reply[13] != 4096 || $gpu_reply[14] != 1152
        echo Missing triangle capture\n
        quit 1
    end
    python assert struct.unpack("<4096I", ram.read_memory(int(gdb.parse_and_eval("$shot"))+8, 16384)) == tuple(pixels)
else
    if $gpu_reply[12] || $gpu_reply[13] || *(unsigned int*)($shot+4)
        echo Published damaged triangle\n
        quit 1
    end
end
ack
check_frame
end
check_triangle 14
check_triangle 15
check_triangle 0
