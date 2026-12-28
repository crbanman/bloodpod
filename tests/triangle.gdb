define start_scene
set {unsigned int}($shot+4) = 17
set {unsigned int}0x3b000680 = 0
set {unsigned int}$rx = 0x42507ec0
set {unsigned int}($rx + 4) = 0x400000 + $arg0
set {unsigned int}($usbbase + 0x14) = 0x80000
set {unsigned int}($usbbase + 0xb08) = 8
thbreak *n72_read32 if $r0 == 0x3940000c
continue
if *$wrap_reset != 1 || *$gpu_gate != 0x11f || *(unsigned int*)($shot+4) != 0
    echo Bad GPU reset or stale capture\n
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
end
thbreak *n72_read32 if $r0 == 0x3b00012c
continue
set *$gpu_status = 0
thbreak *n72_read32 if $r0 == 0x3b00012c
continue
end

define finish_scene
thbreak *n72_read32 if $r0 == 0x3b00012c
continue
if *(unsigned int*)0x3b000134 != $arg1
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
    echo Invalid GPU result or clock restore\n
    quit 1
end
end

# Simulate the rasterizer writing the right image, a bad pixel or an overrun.
define check_triangle
start_scene 1
python
assert struct.unpack("<2048I", ram.read_memory(base, 8192)) == (0xbad43210,) + tuple(scene+i*4096 for i in range(1,7)) + (0xbad43210,)*2041
end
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
finish_scene $arg0 0x4c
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

# Simulate the 16x16 benchmark cases. Inspect the CPU reference, sparse
# mappings and actual commands before supplying any GPU completion.
define check_bench
start_scene $arg0
set $sample = $arg0
python
sample = int(gdb.parse_and_eval("$sample"))
src = int(gdb.parse_and_eval("(unsigned int)&mbx_sprite"))
cpu = int(gdb.parse_and_eval("(unsigned int)&mbx_cpu"))
assert src == scene+0x2b000 and cpu == src+65536
mapped = {1, 2, 3, 4, 5, 6, 7}
if sample == 6:
    mapped.add(43)
    fifo = struct.unpack("<16I", ram.read_memory(0x3ba00000, 64))
    assert fifo[1:4] == (8192, 0x94060040, 0x2b000) and fifo[9] == 0x100010
else:
    assert struct.unpack("<I", ram.read_memory(0x3b000660, 4)) == (320,)
    assert struct.unpack("<I", ram.read_memory(scene+0x10d4, 4)) == ((0x60a00040 if sample == 2 else 0x61200040),)
assert struct.unpack("<1024I", ram.read_memory(base, 4096)) == tuple(scene+i*4096 if i in mapped else 0xbad43210 for i in range(1024))
pixels = [(i*0x112233+0x102030) & 0xffffff for i in range(320*16)]
assert struct.unpack("<5120I", ram.read_memory(scene+8192, 20480)) == tuple(pixels)
out = pixels.copy()
for i in range(256):
    j = (i//16)*320 + i%16
    if sample == 2:
        pixels[j] = out[j] = 0xe04060
    elif sample == 6:
        pixels[j] = out[j] = 0xff000000 | (i*0x112233 & 0xffffff)
    else:
        old = pixels[j]
        pixels[j] = out[j] = 0
        for shift in (0,8,16):
            channel = (old >> shift) & 255
            ink = (0xe04060 >> shift) & 255
            pixels[j] |= (channel+ink)//2 << shift
            out[j] |= (channel+ink+(channel==255))//2 << shift
assert struct.unpack("<5120I", ram.read_memory(cpu, 20480)) == tuple(pixels)
ram.write_memory(scene+8192, struct.pack("<5120I", *out))
end
if $arg1 == 16
    set {unsigned int}($scene+8192+64) = 0
end
set *$gpu_status = $arg2
finish_scene $arg1 $arg2
if $arg1 == 17 && $gpu_reply[15] != 3
    echo Wrong number of saturated tint pixels\n
    quit 1
end
ack
check_frame
end
check_bench 2 0 0x4c
check_bench 6 0 0x400
check_bench 10 17 0x4c
check_bench 10 16 0x4c
