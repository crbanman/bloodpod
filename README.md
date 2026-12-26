# BloodPod

An experimental bare-metal operating system in [Blood](https://github.com/anomalyco/blood)
for the second-generation iPod touch (N72AP).

The kernel draws a 320 × 480 test pattern with a blinking white square. We package
it as a FIT image that N72 U-Boot loads in QEMU. The emulator uses simulated
peripheral registers. Physical boot, USB recovery and the panel remain unverified.

## Run locally

Install the [development tools](docs/operations/00_development.md) and run the kernel checks.

```sh
make verify
```

With the optional ARM build tools, run `make uboot-smoke` for the upstream
loader or `make recovery-smoke` for the download and retry path. These checks
run without an iPod.

The [board image](arch/arm/n72ap/) assumes an initialized display and a specific
RAM layout. Do not flash it to a device.

[Plans](docs/plans.md) · [Documentation](docs/README.md) · [Working on BloodPod](AGENTS.md) · [MIT License](LICENSE)
