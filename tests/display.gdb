# Two different scanlines permit a switch. A later input must wait for
# the simulated latch while EP0 and screenshot reads keep working.
set $line = $clcd + 0x1b14
set $base = $clcd + 0x24
set $back = (unsigned int)&backbuffer
set $display = (unsigned int*)&display_state
set {unsigned int}$line = 10 << 9
setup 0x425068c0 0x280000 40
if *(unsigned int*)$tx != $display[0] || *(unsigned int*)($tx + 36) != *(unsigned int*)$timer
    echo Invalid display report\n
    quit 1
end
ack
check_frame
setup 0x425068c0 0x200001 32
if *(unsigned int*)$tx != 0 || *(unsigned int*)($tx + 12) != *(unsigned int*)$clcd || *(unsigned int*)($tx + 16) != 1
    echo Incorrect panel readback\n
    quit 1
end
ack
set {unsigned int}$line = 30 << 9
check_frame
drive_view 0x00085c40 0 0x208
if *(unsigned int*)$base != $back || $display[8] != 1 || $display[10] != 31
    echo Missing private scanout buffer\n
    quit 1
end
set {unsigned int}$back = 0x123456
setup 0x425055c0 0x100000 16
if *(unsigned int*)($shot + 8) != 0x123456
    echo Snapshot missed the submitted buffer\n
    quit 1
end
ack
check_frame
setup 0x425069c0 0x40001 4
if *(unsigned int*)($shot + 4) != 0 || *(unsigned int*)($shot + 8) != 0x123456
    echo Benchmark copy missed the latest page or retained a stale capture\n
    quit 1
end
ack
check_frame
setup 0x42505d40 0 0
if $display[11] != 1 || *(unsigned int*)$base != $back
    echo Released scanout before the line counter wrapped\n
    quit 1
end
ack
set {unsigned int}$line = 0
expect_view 0
if *(unsigned int*)$base != $fb || $display[5] != 1 || $display[8] != 0
    echo Lost the deferred Home redraw\n
    quit 1
end
