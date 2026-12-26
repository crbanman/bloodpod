# BloodPod

An experimental bare-metal operating system in [Blood](https://github.com/anomalyco/blood)
for the second-generation iPod touch (N72AP).

The kernel draws a 320 × 480 test pattern with a blinking white square. We package
it for N72 U-Boot and run the extracted ARM1176 code in QEMU with simulated display
and timer registers. The physical boot and panel are still unverified.

## Run locally

Install the [development tools](docs/operations/00_development.md) and run the full check.

```sh
make verify
```

No iPod is required. The [board image](arch/arm/n72ap/) assumes an initialized display
and a specific RAM layout. Do not flash it to a device.

[Plans](docs/plans.md) · [Documentation](docs/README.md) · [Working on BloodPod](AGENTS.md) · [MIT License](LICENSE)
