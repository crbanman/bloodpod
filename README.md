# BloodPod

An experimental bare-metal operating system in [Blood](https://github.com/anomalyco/blood)
for the second-generation iPod touch (N72AP).

BloodPod boots from RAM on a physical N72AP. On the 320 × 480 display,
Volume Up opens **System** for brightness controls, battery and kernel status.
Volume Down opens the
[diagnostics console](docs/operations/00_development.md#expected-display).
Briefly press Home to return. The [optional touch build](docs/operations/00_development.md#touchscreen-ram-test)
uses the iPod’s own firmware and calibration for navigation and live coordinates.
After a minute without input the backlight turns off. Touch the screen or
press a button to wake it, then release before using a control.

With the private NAND read program, **Files** browses the iPod’s System
volume read-only. Tap a folder to open it or **Up** to go back. File
contents and the Data volume stay closed.

Tap **Restart** and confirm, or press and release Power followed by Volume Up.
On the configured test iPod this returns to the picker, which
defaults to [recovery U-Boot for the next USB download](docs/operations/00_development.md#reload-over-usb).

[USB diagnostics](docs/operations/00_development.md#live-usb-diagnostics)
let a Linux host [drive the shell](docs/operations/00_development.md#drive-the-shell-over-usb),
[transfer data in RAM](docs/operations/00_development.md#transfer-data-in-ram),
capture PNG screenshots, follow the kernel log, check timer wakeups and
restart a responsive iPod. The `user-test` command runs a built-in
Blood program in user mode and checks preemption and recovery from a protected read.
The USB ID is for private testing only.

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
