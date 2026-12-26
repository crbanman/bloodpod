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

The [N72 U-Boot configuration](https://github.com/n72-linux/u-boot/blob/1af1ab2e64d7fbe9c68362b38b3ee3d6ac0c6084/configs/apple_n72_defconfig)
uses `bootm` at 0x09000000. The [FIT image](../../arch/arm/n72ap/bloodpod.its)
pairs the raw kernel with a minimal [device tree](../../arch/arm/n72ap/n72ap.dts).
The Linux OS tag selects the ARM calling convention. BloodPod ignores the incoming
register arguments and uses a fixed board layout.

The [linker](../../arch/arm/n72ap/kernel.ld) places the kernel and stack in a 2 MiB
window at 0x08010000, clear of the low page, initial loader stack and staged FIT.
The loader must leave that window free and enter in little-endian ARM supervisor
mode with MMU and caches off. [Startup](../../arch/arm/n72ap/start.S) parks on a
mode, endian or control register mismatch before initializing RAM.

The loader owns [panel setup](https://github.com/n72-linux/u-boot/blob/1af1ab2e64d7fbe9c68362b38b3ee3d6ac0c6084/board/apple/n72/display.c).
Before painting, startup checks both display enable bits and the window settings
for a packed 320 × 480 XRGB8888 buffer at 0x0fc00000. Blood receives a slice
length in pixels. The kernel polls [Timer F](https://github.com/n72-linux/u-boot/blob/1af1ab2e64d7fbe9c68362b38b3ee3d6ac0c6084/arch/arm/mach-s5l87xx/s5l87xx-timer.c)
at 0x3c7000b4 and redraws when bit 19 of elapsed microseconds changes. It never
writes display or timer registers.

## What the boot tests cover

`make smoke` loads the extracted kernel directly. `make uboot-smoke` starts the
[upstream loader](https://github.com/n72-linux/u-boot/tree/1af1ab2e64d7fbe9c68362b38b3ee3d6ac0c6084)
at 0x0b000000. [GDB](../../tests/n72.gdb) supplies synthetic timer, GPIO and
panel responses in flat RAM. U-Boot programs the display window, processes the
FIT and enters BloodPod. Both paths run the [kernel checks](../../tests/boot.gdb).
Neither confirms panel scanout or physical timing.

The standard build boots a valid staged FIT immediately. Otherwise it offers
[one USB DFU target](../../tests/dfu.gdb) covering 16 MiB of RAM at 0x09000000.
The [recovery build](../../arch/arm/n72ap/recovery.config) clears that window
before every download. This prevents a hung kernel from booting again from
stale RAM and keeps a partial download from reusing old bytes. U-Boot checks
the incoming image with `iminfo` before `bootm` and retries on failure.

Both builds require a way to enter U-Boot after reset. Its USB service ends
when it hands off to BloodPod. The [upstream installation guide](https://github.com/n72-linux/n72-linux/blob/main/docs/guide/installation.md)
covers persistent dual boot on MC units. A RAM-only entry path on early MB units
remains unconfirmed.
