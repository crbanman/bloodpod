# Development on Linux

Use x86-64 Linux with the [pinned Blood toolchain](../../package.blood). Install
the matching [official release](https://github.com/anomalyco/blood/releases/tag/v0.0.22)
and keep its standard store beside the executable. With an installed Blood toolchain
manager, run `blood toolchain install 0.0.22`. Check `blood --version` from the root.

On Ubuntu, install missing host tools with the following command.

```sh
sudo apt-get install --no-install-recommends make git binutils clang lld qemu-system-arm
```

Use Clang 16 or newer with ARM support. The build also recognizes an unpacked Ubuntu
QEMU package and its libraries under `.local/qemu/`. Use `make smoke QEMU=/path/to/qemu-system-arm`
to select a different executable.

| Goal | Command |
| --- | --- |
| Run Blood tests | `make test` |
| Link an ARM image | `make kernel` |
| Run the ARM image and compare its frame | `make smoke` |
| Run all checks including lint and whitespace | `make verify` |

## Diagnose a failure

- For a missing export, inspect `build/ir/` and `build/kernel.ll`. The compiler
  follows calls from `main` when choosing which definitions to emit.
- For a link failure, inspect `nm -u build/kernel.o` for runtime dependencies.
  Use `readelf -A build/bloodpod.elf` to confirm the CPU architecture.
- A nonzero guest exit indicates a rejected buffer or trap. A timeout can indicate
  a bad entry address or failure to reach the semihosting call.
- For a checksum mismatch, inspect the raw little-endian bytes of `build/frame.xrgb`.
  With FFmpeg installed, preview them using
  `ffplay -f rawvideo -pixel_format bgr0 -video_size 320x480 -loop 0 build/frame.xrgb`.

The smoke test uses native semihosting. Run it only on trusted source because the
guest can request host operations. It needs no USB access or device firmware.
