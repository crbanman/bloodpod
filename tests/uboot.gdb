# Start at N72 U-Boot with only the FIT staged. QEMU provides flat RAM in
# place of the board peripherals. Let U-Boot program the CLCD window itself.
if $pc != 0x0b000000 || *(unsigned int*)&_start != 0
    echo Expected U-Boot entry and an empty kernel destination\n
    quit 1
end

source tests/n72.gdb
hbreak *_start
continue
delete breakpoints
# ARM bootm supplies a big-endian FDT header in RAM through r2.
if $pc != (unsigned int)&_start || $r0 != 0 || *(unsigned int*)$r2 != 0xedfe0dd0
    echo Invalid U-Boot handoff\n
    quit 1
end
cd build/uboot
dump binary memory loaded.bin $pc ($pc + $kernel_size)
