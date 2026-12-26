# Development on Linux

Use x86-64 Linux with [Blood 0.0.22](https://github.com/anomalyco/blood/releases/tag/v0.0.22).
Keep the standard store beside the host executable. With Blood already installed,
run `blood toolchain install 0.0.22`. Check `blood --version` from the root.

On Ubuntu, install missing host tools with the following command.

```sh
sudo apt-get install --no-install-recommends make git binutils clang lld qemu-system-arm gdb-multiarch u-boot-tools device-tree-compiler
```

The first build fetches [the pinned compiler source](../../toolchain/build.mk),
checks its commit and builds a patched compiler in `build/arm/`. This can take several
minutes. The host installation stays unchanged. Changes to the patch rebuild the
compiler. Edit the patch in the repository, as the build replaces its source copy.

| Goal | Command |
| --- | --- |
| Run host tests | `make test` |
| Link the board ELF | `make kernel` |
| Package and check the U-Boot image in `build/bloodpod.itb` | `make fit` |
| Run the extracted kernel under QEMU and check frames and reset request | `make smoke` |
| Exercise the compiler target tables | `make toolchain-test` |
| Run kernel checks, boot test, lint and whitespace checks | `make verify` |

The [boot test](../../tests/boot.gdb) uses a local Unix socket. It requires no
firmware, device connection or network listener. Override `QEMU` and `GDB` on the
make command line for custom executables.

## Optional N72 U-Boot check

```sh
sudo apt-get install --no-install-recommends build-essential gcc-arm-none-eabi \
    binutils-arm-none-eabi bc bison flex libssl-dev python3-setuptools swig
make -j4 uboot-smoke
```

`make uboot` builds just the loader at `build/uboot/out/u-boot.bin`. The
[build rule](../../toolchain/uboot.mk) checks out N72 v1.0.0 under `build/uboot/src`,
checks the commit and requires a clean source tree. U-Boot stays a separate
GPL-licensed binary outside the BloodPod FIT.

`make uboot-smoke` runs U-Boot twice in QEMU. With no image staged, it checks
the configured USB download target before enumeration. With the FIT staged,
it compares the loaded kernel byte for byte and runs the same frame checks as
`make smoke`. Inspect the resulting frames in `build/uboot/`. Neither command
accesses a USB device.

### Recovery build

`make uboot-recovery` builds a separate loader at
`build/uboot/recovery/u-boot.bin` that waits for a fresh download on each boot.
`make recovery-smoke` starts it with a valid but stale FIT, sends a truncated
header, then retries with the complete BloodPod image. The [test](../../tests/recovery.gdb)
calls U-Boot’s DFU functions in QEMU and checks the received FIT, loaded kernel
and display frames. GDB supplies the data and detach events. Physical USB transfers
and reconnects remain untested.

On Linux, `dfu-util --list --device 05ac:ff00` is a read-only check for the
[N72 U-Boot USB interface](https://github.com/n72-linux/n72-linux/blob/main/docs/guide/recovery.md).
Expect a single `payload` target at alternate 0. A successful listing alone
does not establish that a reset returns to the loader.

## Expected display

The left half is red. The right half is green above blue. A white 32 × 32 square
inset 16 pixels from the top left should toggle every 0.52 seconds. A static
pattern does not demonstrate that the timer works.

Release all buttons after leaving the picker. Press each key separately. Look for
a white bar at the top right for Power, a square at the bottom for Home and
a plus or minus on the left for volume.

For a restart, hold **Power + Volume Up** together for two seconds. Releasing
early cancels. Once the bar is full, release all buttons to request a reset.
This gesture needs the new kernel and a working timer. A hung kernel still
requires a hardware restart.

## Diagnose a failure

- Inspect the target triple and layout in `build/ir/`. The kernel compiles without
  std. A missing runtime symbol needs a real board implementation or a change in
  the calling code.
- Check `readelf -A -l build/bloodpod.elf` for architecture and load ranges.
- On a checksum mismatch inspect `build/frame.xrgb`, `build/marker.xrgb` and `build/controls.xrgb`. With FFmpeg installed, run
  `ffplay -f rawvideo -pixel_format bgr0 -video_size 320x480 -loop 0 build/frame.xrgb`.
