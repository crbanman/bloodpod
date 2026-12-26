# BloodPod

An experimental bare-metal operating system in [Blood](https://github.com/anomalyco/blood)
for the second-generation iPod touch (N72AP).

The 320 × 480 test pattern and blinking square have run on a physical iPod.
The kernel now shows [button presses and restart progress](docs/operations/00_development.md#expected-display).
The new controls and reset request have only been tested in QEMU with simulated
registers. Physical USB recovery remains unverified.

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
