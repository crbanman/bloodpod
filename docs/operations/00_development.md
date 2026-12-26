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
| Run the extracted kernel under QEMU and verify both frames | `make smoke` |
| Exercise the compiler target tables | `make toolchain-test` |
| Run kernel checks, boot test, lint and whitespace checks | `make verify` |

The [boot test](../../tests/boot.gdb) uses a local Unix socket. It requires no
firmware, device connection or network listener. Override `QEMU` and `GDB` on the
make command line for custom executables.

## Expected display

The left half is red. The right half is green above blue. A white 32 × 32 square
inset 16 pixels from the top left should toggle every 0.52 seconds. A static
pattern does not demonstrate that the timer works.
The test checks the initial frame, the marked frame and the return to the original.

## Diagnose a failure

- Inspect the target triple and layout in `build/ir/`. The kernel compiles without
  std. A missing runtime symbol needs a real board implementation or a change in
  the calling code.
- Check `readelf -A -l build/bloodpod.elf` for architecture and load ranges.
- On a checksum mismatch inspect `build/frame.xrgb` and `build/marker.xrgb`. With FFmpeg installed, run
  `ffplay -f rawvideo -pixel_format bgr0 -video_size 320x480 -loop 0 build/frame.xrgb`.
