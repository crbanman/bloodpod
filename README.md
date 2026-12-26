# BloodPod

An experimental bare-metal operating system in [Blood](https://github.com/anomalyco/blood)
for the second-generation iPod touch (N72AP).

The first kernel runs on a virtual ARM1176 CPU in QEMU. A small assembly entry sets up
the stack and hands a buffer to Blood, which paints a 320 × 480 test pattern. The test
compares every byte with a known frame. Physical boot and display support are still open.

## Run locally

Install the [development tools](docs/operations/00_development.md) and run the full check.

```sh
make verify
```

No iPod is required. The resulting `build/bloodpod.elf` uses a QEMU memory map and
semihosting. Do not flash it to a device.

[Documentation](docs/README.md) · [Working on BloodPod](AGENTS.md) · [MIT License](LICENSE)
