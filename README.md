# BloodPod

An experimental bare-metal operating system in [Blood](https://github.com/anomalyco/blood)
for the second-generation iPod touch (N72AP).

The ARM1176 image runs under QEMU at the proposed N72AP load address. Assembly
sets up the stack and hands Blood a framebuffer for a 320 × 480 test pattern. The test
compares every byte with a known frame. Physical boot and display support are still open.

## Run locally

Install the [development tools](docs/operations/00_development.md) and run the full check.

```sh
make verify
```

No iPod is required. The [board image](arch/arm/n72ap/) assumes an initialized display
and a specific RAM layout. Do not flash it to a device.

[Plans](docs/plans.md) · [Documentation](docs/README.md) · [Working on BloodPod](AGENTS.md) · [MIT License](LICENSE)
