# BloodPod

BloodPod is an experimental bare-metal operating system written in
[Blood](https://github.com/anomalyco/blood). It boots from RAM on a
second-generation iPod touch (N72AP).

<p align="center">
  <a href="docs/screenshots/tour.gif"><picture>
    <source media="(prefers-reduced-motion: reduce)" srcset="docs/screenshots/home.png">
    <img src="docs/screenshots/tour.gif" width="480" alt="BloodPod opens the blood simulation in Flux, live CPU stats, Surge and the landscape platformer Suture">
  </picture></a>
</p>

This [tour](docs/screenshots/tour.gif) was captured over USB from the iPod.
The two games, [Surge](apps/surge/) and [Suture](apps/suture/), were
[installed in RAM](docs/operations/00_development.md#install-an-app-in-ram).

<p align="center">
  <a href="docs/screenshots/deck.png"><img src="docs/screenshots/deck.png" width="160" alt="Deck with Stats, a live GPU panel and two example shortcuts"></a>
  <a href="docs/screenshots/files.png"><img src="docs/screenshots/files.png" width="160" alt="Files showing folders and files on the iPod’s System volume"></a>
  <a href="docs/screenshots/system.png"><img src="docs/screenshots/system.png" width="160" alt="System showing uptime, interrupts, USB, battery voltage and brightness controls"></a>
  <a href="docs/screenshots/console.png"><img src="docs/screenshots/console.png" width="160" alt="Console showing touch coordinates, the timer and all four hardware buttons"></a>
</p>

## On the iPod

- **[Home](docs/screenshots/home.png)** shows six built-in tiles from the
  [app registry](apps/registry.json) and up to two installed apps.
  Press Home to leave any app.
- **[Flux](docs/screenshots/flux.png)** simulates a pool of blood. Tap to
  scatter drops, drag to stir and lift to let them settle. Tap **Twist**
  to rotate a wire sculpture by hand and **Blood** to return. Volume
  changes the number of drops or lines. The corners show FPS and peak
  paint time.
- **[Deck](docs/screenshots/deck.png)** connects to a Linux computer over USB.
  Run [`make deck`](docs/operations/00_development.md#desktop-companion)
  for live [CPU stats](docs/screenshots/stats.png) from Home or Deck. The example profile
  adds a [GPU dashboard](docs/screenshots/gpu.png) and two command shortcuts.
  On the GPU dashboard, tap **Hold** to freeze a reading and **Resume** to catch up.
- **[Files](docs/screenshots/files.png)** previews text and hex on a
  [writable RAM disk](docs/operations/00_development.md#named-ram-files).
  With the private NAND read program, switch between RAM and the read-only
  System volume. The Data volume stays closed.
- **[System](docs/screenshots/system.png)** shows battery voltage, kernel
  activity and brightness controls.
- **[Console](docs/screenshots/console.png)** shows live touch coordinates,
  button presses and the hardware timer.

The [optional touch build](docs/operations/00_development.md#touchscreen-ram-test)
uses the iPod’s own firmware and calibration.
Press **Power** to put the LCD to sleep, even during live Deck updates.
Drawing stops while the display sleeps. USB stays available.
Press Power again to resume or Home to wake at the launcher.
After a minute of inactivity outside a live Deck session, the screen
also sleeps automatically. A touch or any button wakes it then.

Hold **Power** for two seconds, tap **Restart** and confirm to reboot.
On the configured test iPod this returns to the picker, which
defaults to [recovery U-Boot for the next USB download](docs/operations/00_development.md#reload-over-usb).

## Over USB

[USB diagnostics](docs/operations/00_development.md#live-usb-diagnostics)
let a Linux host [drive the shell](docs/operations/00_development.md#drive-the-shell-over-usb),
[transfer data in RAM](docs/operations/00_development.md#transfer-data-in-ram),
capture PNG screenshots, follow the kernel log, check timer wakeups and
restart a responsive iPod. Upload a short audio clip and tap **Play Sound**
on Home to hear it through the [built-in speaker](docs/operations/00_development.md#built-in-speaker).

[System](apps/system/main.blood), [Console](apps/console/main.blood),
[Flux](apps/flux/main.blood), [CPU Stats](apps/stats/main.blood) and the
[GPU dashboard](apps/dashboard/main.blood)
ship as separate user-mode Blood apps.
[Reload an app over USB](docs/operations/00_development.md#reload-a-bundled-app)
with a command like `make run-app APP=flux`. Replacements survive switching
apps and last until reboot.

The `user-test` command runs a built-in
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
