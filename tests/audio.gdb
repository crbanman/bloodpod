# Simulate a stuck PL080. A missed terminal count must release the
# pinned upload, stop DMA and TX, and drop the amp enable even with
# I2C unavailable.
set $audio = (unsigned int*)&audio_state
set $dma = (unsigned int*)0x38200000
set $i2s = (unsigned int*)0x3ca00000
set $audio[0] = 10
set $audio[2] = 42
set $audio[3] = 1
set $audio[5] = 19200
set $audio[15] = 3
set $audio[17] = *(unsigned int*)$timer - 900000
set $light[5] = *(unsigned int*)$timer - 2000
set $dma[68] = 0xa81
set $i2s[2] = 6
hbreak *n72_write32 if $r0 == 0x3cf001e0 && $r1 == 0xe020f
set $mute_break = $bpnum
continue
disable $mute_break
if $pc != (unsigned int)&n72_write32
    echo Audio timeout missed amplifier shutdown\n
    quit 1
end
check_frame
if $audio[0] != 0 || $audio[1] != 9 || $dma[68] != 0 || $i2s[2] != 0 || $i2s[0] != 0x20
    echo Audio timeout left playback active\n
    quit 1
end
setup 0x42506bc0 0x200000 32
if *(unsigned int*)($tx + 4) != 9 || *(unsigned int*)($tx + 24) != 900000
    echo Missing DMA timeout diagnostics\n
    quit 1
end
ack
check_frame
