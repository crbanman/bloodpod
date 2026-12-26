# Architecture

## Compiler boundary

The [local patch](../../toolchain/armv6.patch) adds a freestanding ARM1176 target to
Blood 0.0.22. Blood emits 32-bit little-endian ARM IR. Clang must accept the target
without overriding it. The build asks Blood for library exports so the board owns
the entry point. No host runtime, standard library or unwinding support is linked.

Keep the C boundary to integer scalars and slices. The patch refuses by-value C
aggregates. Blood 0.0.22 shares its last OS selection bit between freestanding code
and Wasm. Avoid OS-conditional declarations in the kernel. Host tests can use std
and live in separate `*_tests.blood` files so they stay out of target compilation.

## Board handoff

The [linker](../../arch/arm/n72ap/kernel.ld) uses the [N72 project’s DRAM map](https://github.com/n72-linux/n72-linux/blob/main/docs/architecture/boot-chain.md).
The kernel window is our choice inside that map. A loader must reserve it, load the ELF
segments at their linked addresses and enter in privileged little-endian ARM state
with the MMU and caches off. It must leave the panel scanning the specified packed
XRGB8888 buffer. The framebuffer stays outside ELF load segments so loading cannot
clear the live display.

[Startup](../../arch/arm/n72ap/start.S) passes a pixel count, since Blood takes the
slice length in elements. The [boot test](../../tests/boot.gdb) checks the handoff,
including bad arguments, without adding emulator calls to the image. QEMU maps
enough flat RAM to cover the physical addresses. It cannot confirm that a real
loader leaves that RAM free or that the panel scans it.
