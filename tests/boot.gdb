set pagination off
set confirm off
set architecture arm
set endian little
target remote build/qemu.sock
set $fb = 0x0fc00000
set $end = $fb + 320 * 480 * 4
set {unsigned int}($fb - 4) = 0xabcde001
set {unsigned int}$end = 0xabcde002
set {unsigned int}&boot_status = 0xdeadbeef
hbreak *paint
hbreak *halt
continue
if $pc != (unsigned int)&paint || ($cpsr & 0xe0) != 0xc0
    echo Expected ARM state with IRQ and FIQ masked\n
    quit 1
end
if $sp != (unsigned int)&stack_top || ((unsigned int)$sp & 7) != 0 || *(unsigned int*)&boot_status != 0
    echo Stack or BSS initialization failed\n
    quit 1
end
if $r0 != $fb || $r1 != 320 * 480
    echo Invalid framebuffer pointer or pixel count\n
    quit 1
end
continue
if $pc != (unsigned int)&halt || *(unsigned int*)&boot_status != 0
    echo Kernel failed before halt\n
    quit 1
end
if *(unsigned int*)($fb - 4) != 0xabcde001 || *(unsigned int*)$end != 0xabcde002
    echo Framebuffer boundary overwritten\n
    quit 1
end
dump binary memory build/frame.xrgb $fb $end

# Re-enter the same image and inject invalid arguments at the ABI boundary.
set $pc = (unsigned int)&_start
continue
set $r1 = 1
continue
if $pc != (unsigned int)&halt || *(unsigned int*)&boot_status != 1
    echo Blood did not reject a short slice\n
    quit 1
end
set $pc = (unsigned int)&_start
continue
set $r0 = 0
continue
if $pc != (unsigned int)&halt || *(unsigned int*)&boot_status != 2
    echo Null slice failed to reach the fatal trap\n
    quit 1
end
disconnect
