# Architecture

## What the build relies on

Blood's [target list](https://github.com/anomalyco/blood/blob/dev/docs/targets.md)
has no freestanding ARMv6 profile. The [build](../../Makefile) starts with wasm32
because its pointers and C size arguments are 32 bits. It takes only the LLVM module
defining the exported renderer, drops target metadata and lets Clang lower that
module for ARM1176. No WebAssembly interpreter runs on the target.

Equal pointer width alone does not guarantee identical ABIs. Keep exported calls to
simple scalars and explicitly checked buffers. Recheck the generated IR and ARM
execution when changing Blood versions or passing new data types. Runtime modules,
thread-local state and target-specific intrinsics require separate porting work.
Replace the bridge when Blood supports a freestanding ARMv6 target.

## Boot contract

[Startup](../../arch/arm/qemu/start.S) supplies an aligned stack and calls
[paint](../../kernel/display.blood) with a valid, exclusively writable pointer and
an element count. Passing a byte count would describe four times the reserved memory.
The [linker script](../../arch/arm/qemu/kernel.ld) owns the region and exports its
size for the caller and test runner. The ARM link discards the host compiler entry.

QEMU provides a flat memory region and an exit mechanism. The host reads the frame
after exit, so a successful call that wrote the wrong bytes still fails verification.
The expected pattern has a red left half and a right half split into green above blue.

## Physical hardware

A hardware port must establish the real load address, stack, memory ownership,
display format and stride before handing over a surface. The emulator addresses
and exit call have no meaning on N72AP. Keep those details in separate board code.
The [N72 Linux hardware notes](https://github.com/n72-linux/n72-linux) are a useful
reference for peripherals. The [installation guide](https://github.com/n72-linux/n72-linux/blob/main/docs/guide/installation.md)
targets the MC revision. Board identity alone cannot establish flash compatibility.
