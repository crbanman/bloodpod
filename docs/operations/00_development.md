# Development on Linux

Use x86-64 Linux with [Blood 0.0.22](https://github.com/anomalyco/blood/releases/tag/v0.0.22).
Keep the standard store beside the host executable. With Blood already installed,
run `blood toolchain install 0.0.22`. Check `blood --version` from the root.

On Ubuntu, install missing host tools with the following command.

```sh
sudo apt-get install --no-install-recommends make git python3 binutils clang lld qemu-system-arm gdb-multiarch u-boot-tools device-tree-compiler
```

The first build fetches [the pinned compiler source](../../toolchain/build.mk),
checks its commit and builds a patched compiler in `build/arm/`. This can take several
minutes. The host installation stays unchanged. Changes to the patch rebuild the
compiler. Edit the patch in the repository, as the build replaces its source copy.

| Goal | Command |
| --- | --- |
| Run host tests and simulated DFU transfers | `make test` |
| Build the Linux companion without connecting to USB | `make companion` |
| Build one bundled app locally | `make app APP=stats` |
| Link the board ELF | `make kernel` |
| Package and check the U-Boot image in `build/bloodpod.itb` | `make fit` |
| Run the extracted kernel under QEMU and check frames and reset request | `make smoke` |
| Check compiler target tables and export frame requirements | `make toolchain-test` |
| Run kernel checks, boot test, lint and whitespace checks | `make verify` |

The [boot test](../../tests/boot.gdb) uses local Unix sockets for GDB and QTest. It requires no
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
and display frames. GDB supplies the data and detach events.

## Reload over USB

The MB-class test iPod has a modified loader that accepts recovery U-Boot.
The picker defaults to Linux after five seconds. Holding Volume Down at
startup selects iOS. A normal BloodPod restart followed by the default choice
brought back the [U-Boot USB interface](https://github.com/n72-linux/n72-linux/blob/main/docs/guide/recovery.md)
after about 16 seconds. BloodPod exposes a separate diagnostics device after boot.

Install `dfu-util` on the host for physical tests. Once U-Boot is waiting,
run `make deploy`. It runs `make verify`, checks for a single `05ac:ff00`
target named `payload` at alternate 0, then sends `build/bloodpod.itb` to RAM
on that USB port. To check for the target without sending anything, run
`dfu-util --list --device 05ac:ff00`.

[The deployment script](../../tools/deploy.sh) sends the FIT without `-R` and then
detaches with `-e` so U-Boot exits DFU directly into `bootm` instead of racing a
post-detach USB reset (`do_reset`). Confirm the BloodPod home screen appears before
assuming a boot succeeded.

### Desktop companion

Run `make deck` as your normal Linux user from the repository root.
Plug in the iPod and open **Deck** on Home. **Stats** shows CPU history,
RAM usage and temperature. The chart scales to the peak of the last
48 samples, taken about once a second. Temperature shows `--` if no
supported sensor is available. Tap **< Shortcuts** to return to the grid.

Use `.local/deck.json` (ignored by Git) for up to three tiles. This demo
opens a live GPU panel and leaves two commands that print to the host
terminal.

```json
[
  {"label":"GPU","panel":"gpu"},
  {"label":"DISK","argv":["df","-h","."]},
  {"label":"REPO","argv":["git","status","--short","--branch"]}
]
```

One slot can use `"panel":"gpu"` in place of `argv`. While open, the
companion queries the first NVIDIA GPU via `nvidia-smi` about once a
second. If the tool or GPU is missing, the panel shows **Data unavailable**.
Tap **Hold** to freeze a sample and see how long it has been held.
**Resume** shows the latest sample. **< Deck** returns to the grid.
Stats and ordinary shortcuts work independently. If a panel stops,
tap its tile again to launch with fresh state.

Labels fit eight printable ASCII characters. The [companion](../../companion/main.blood)
reads the file on each connection. Missing slots stay disabled. Commands
run as your user from the repository root, with each argument passed
literally. The iPod shows running, done or failed. Only one command
can run at a time. USB input can also trigger shortcuts, so only use
a trusted device and commands you are comfortable running with one tap.

Keep the launcher running across cable changes and RAM boots. It checks
each new device and reloads the profile. A live Deck keeps the screen
awake until you press Power. Within three seconds of losing the link,
shortcuts turn off and the readings clear. If usbfs requires root, the launcher uses sudo to
open the device and drops privileges before starting the companion.
Sudo may prompt again after credentials expire. Ctrl-C stops the
launcher. No service is installed.

### Install an app in RAM

With BloodPod running over USB, try [Ink](../../apps/ink/), a mirrored
drawing pad built separately from the boot image.

```sh
make install-app APP=ink
python3 tools/bloodpod.py apps
```

Tap **Ink** on Home and drag inside the corner marks. Either volume
button clears the drawing. Press Home to leave. Run the same install
command after an edit to replace Ink in place. From Home, run
`python3 tools/bloodpod.py remove-app INK1` to free its slot.
These commands use sudo if usbfs requires it.

Four extra apps fit on Home. Each installation lasts until removal or
restart. The kernel tests the first frame before publishing a tile.
An unsuccessful update keeps the previous code, icon and permissions.
Like a bundled reload, installing replaces the anonymous RAM transfer
and any prepared audio clip. Use only trusted code.

To build your own, copy Ink into a new package in [the workspace](../../apps/workspace.blood).
Rename the package and its `<name>_main` export. Set a unique four-character
uppercase alphanumeric tag, a label of up to ten characters and matching
`needs` in `app.json`. Supply an 11 × 11 `icon.txt` using `#` and `.`.
Use `Display` with optional `Input`, `Timer`, `Frames`, `MultiTouch` (requires
`Input`), `Fullscreen`, `Motion`, `Arena` (`1..82` MiB via `arena_mib`),
`Gpu` (requires `Frames` and `Fullscreen`), `Audio` (requires `Frames` and
`Input`) and `Surface` (requires `Frames`, `Fullscreen` and `Arena`). Leave the
boot registry unchanged. The entire package, including artwork, must fit in
256 KiB. ABI 2 apps receive a 64 KiB workspace and a separate 16 KiB stack
inside their own hardware-ASID address space; workspace and Arena state
persist across app switches until replaced, removed or faulted. Older ABI 1
builds still receive 320 words.
`make app APP=ink` builds locally. To install a prebuilt package, run
`python3 tools/bloodpod.py install-app build/ink.app`.

Run `make install-app APP=touch` for a [fullscreen input test](../../apps/touch/).
Open Touch, hold one pad and tap the other. The crosshairs should move
independently and the peak should reach at least two. Either volume key
resets the peak. Physical Home exits. Remove it with
`python3 tools/bloodpod.py remove-app TCH1`.

Run `make install-app APP=tilt` and open [Tilt](../../apps/tilt/).
Lower each edge in turn. The dot should move toward that edge and
reach the end of the scale at 0.6 g from neutral in either direction.
Tap to make the current grip neutral. This only affects the dot until
you exit Tilt. The numbers always show the unadjusted readings.
`python3 tools/bloodpod.py motion` reads the latest sample in thousandths
of a g. Press Home and check that the sensor returns to idle and the
count stops. Remove Tilt with `python3 tools/bloodpod.py remove-app TLT1`.

Run `make install-app APP=surge` for [Surge](../../apps/surge/).
Tap to start. The drop bounces on landing. Tilt left or right to climb
above the pool, or hold Volume Up for left and Volume Down for right.
Cross either edge to wrap to the other side. Green platforms move. Gold
platforms break on the first bounce. Best floor lasts until you leave the game.
Press Home to exit and use `python3 tools/bloodpod.py remove-app SRG1`
to free the slot.

Run `make install-app APP=suture` for [Suture](../../apps/suture/).
Turn the iPod sideways with Home on the right. Hold a direction at
bottom left and press the up arrow at bottom right to jump. Hold for
height or release early for a short hop. Reach the green door in each
of four courses. Landing on the flag platform sets a checkpoint.
Spikes and the pool send you back, but you keep the gold crosses you
collected. Jump after the final door to replay. Press Home to exit.
Remove the game with `python3 tools/bloodpod.py remove-app SUT1`.

Run `make install-app APP=llm` for **[TINY LLM](../../apps/llm/)**, an offline
freestanding Blood Transformer supporting Q4 GQA Llama, SmolLM2 and Qwen3
(per-head Q/K RMSNorm) models in an 82 MiB Arena. Convert a model locally into
gitignored `build/models/` with [tools/export_llm.py](../../tools/export_llm.py)
(`--synthetic`, `--llama2c` or `--hf-dir`), then stream it directly into the
app's Arena over high-speed USB (~4.5–5.0 MiB/s) or load it directly from NAND:

```sh
python3 tools/export_llm.py --hf-dir build/models/supra2-100m --seq-len 256 -o build/models/supra2-100m.bplm
python3 tools/bloodpod.py llm-load build/models/supra2-100m.bplm --slot 6
python3 tools/bloodpod.py llm-prompt build/models/supra2-100m.bplm "What is an iPod?" --slot 6 \
    --tokenizer build/models/supra2-100m/tokenizer.json
```

Additional standalone apps include [Poly 3D](../../apps/poly/) (`APP=poly`),
[Synth](../../apps/synth/) (`APP=synth`) and [Fractal](../../apps/fractal/)
(`APP=fractal`).

### Reload a bundled app

The boot image includes [System](../../apps/system/main.blood),
[Console](../../apps/console/main.blood), [Flux](../../apps/flux/main.blood),
[CPU Stats](../../apps/stats/main.blood) and the
[GPU dashboard](../../apps/dashboard/main.blood). Edit one package
and run its command while BloodPod is connected over USB.

```sh
make run-app APP=system
make run-app APP=console
make run-app APP=flux
make run-app APP=stats
make run-app APP=dashboard
```

Each command builds just that app, opens it and waits for the kernel
to accept its first display list. System, Console and Flux work offline.
Run `make deck` for CPU history. Add the GPU tile above for live GPU readings.
Use only trusted builds and hosts. USB carries unauthenticated native code.

Replacements stay in RAM until reboot. Each resident app keeps its own
hardware-ASID workspace and Arena across app switches until replaced, removed
or faulted. A malformed image leaves the running app alone. A failed
first call restores the previous image. Later faults stop the app.
Reopen Flux, System, Console or Stats from Home. Deck also offers Stats
and the optional GPU tile.
Only System can request a brightness step, once per matching **−** or **+**
tap. The kernel rejects unauthorized requests with code 12.

The upload replaces the anonymous RAM transfer, including any prepared
audio clip. Named RAM files survive. The host may use sudo for USB access.

The [app registry](../../apps/registry.json) fixes each package's entry
symbol, USB tag, shell location and service grants. Builds regenerate
[the kernel table](../../kernel/registry.blood) and check each `update`
function's `needs` against its grants. Run `make registry` for this check
alone. Reboot with a new kernel to change the registry or shared page layout.

To bundle a grid app at boot, use [Flux](../../apps/flux/) as an example.
Add the package to [the workspace](../../apps/workspace.blood) and an
entry to `apps` with route `grid`, a unique four-character tag, its
exported entry point and its services. The grid supports `Display`,
`Input`, `Timer`, `Frames`, `MultiTouch`, `Fullscreen` and `Motion`. List its package
name as a `target` in `home`.
The six places fill left to right. Replace a tile to make room.
Labels take up to ten uppercase letters, digits or spaces. Icons are
11 rows of 11 pixels under [apps/icons](../../apps/icons/), with `#`
for ink and `.` for empty space. Review the changed Home frames before
updating their checksums.

Open Flux and tilt the iPod to pour the pool toward the low edge.
Stir with several fingers or flick to scatter drops. Volume changes
the count from 24 to 192, starting at 128. Double-tap to show or hide
diagnostics. Tap **Twist** with diagnostics open for 48 to 192 lines
and drag to rotate. The angle holds on release. Tap **Blood** to
resume the pool. FPS counts observed flips per second. The number in ms is the
largest sampled kernel paint time in that interval. It excludes app
computation and the wait for scanout. Allow a full interval after a
change. Compare with `python3 tools/bloodpod.py display --seconds 5`.

### Live USB diagnostics

Use [the Linux host tool](../../tools/bloodpod.py) with Python 3.9+ and
read/write access to the USB device node. The development board uses the
[shared private test ID](https://pid.codes/1209/0001/) `1209:0001`. Do not ship
this ID or grant blanket permissions based on it. The tool requires exactly
one matching product named BloodPod and checks its protocol signature.

| Command | Effect |
| --- | --- |
| `python3 tools/bloodpod.py log` | Print counters and up to 64 recent events |
| `python3 tools/bloodpod.py follow` | Print the log and follow live events until Ctrl+C or disconnect |
| `python3 tools/bloodpod.py display --seconds 5` | Check LCD state and measure paints and observed page flips |
| `python3 tools/bloodpod.py display --bench` | Time full-frame fills, copies and a 64 × 64 patch offscreen |
| `python3 tools/bloodpod.py gpu` | Briefly clock and reset the iPod’s MBX Lite, verify an offscreen 16 × 16 copy and check clock restoration |
| `python3 tools/bloodpod.py gpu --triangle build/triangle.png` | Render a 64 × 64 triangle in private RAM, verify all pixels and save the GPU output |
| `python3 tools/bloodpod.py gpu --bench` | Compare offscreen CPU and GPU fills, opaque sprite copies and half-strength tints |
| `python3 tools/bloodpod.py idle --seconds 5` | Measure interrupt rate, time around WFI and use of the system clock divider |
| `python3 tools/bloodpod.py timer` | Read the idle mode, IRQ count, completed waits and last timer latch |
| `python3 tools/bloodpod.py brightness` | Read preferred and verified backlight levels and screen sleep status |
| `python3 tools/bloodpod.py battery` | Read voltage, estimated capacity, USB power, charger state and sample number |
| `python3 tools/bloodpod.py storage` | Temporarily enable FMSS clocks, reset and identify NAND on both chip selects, then restore the gates |
| `python3 tools/bloodpod.py nand-page 0 128` | Compare two physical page reads on CE0 with the private NAND read program |
| `python3 tools/bloodpod.py partitions` | Verify the read-only partition map and show both volumes with the private NAND read program |
| `python3 tools/bloodpod.py memory` | Show RAM reservations, room for kernel growth, managed pools, VFP11 ID and peak stack use |
| `python3 tools/bloodpod.py spaces` | List resident per-app ASID address spaces, code sizes, generations and Arena sizes |
| `python3 tools/bloodpod.py arena-status` | Read direct high-speed USB EP2 Arena streaming status |
| `python3 tools/bloodpod.py arena-put FILE --slot N` | Stream a raw payload directly into a resident app's Arena |
| `python3 tools/bloodpod.py llm-load MODEL.bplm --slot N` | Stream a BPLM model into TINY LLM's Arena with atomic offset-0 magic publication |
| `python3 tools/bloodpod.py llm-prompt MODEL.bplm "TEXT"` | Send a tokenized prompt directly to TINY LLM's Arena mailbox |
| `python3 tools/bloodpod.py screenshot build/screen.png` | Save the current 320 × 480 screen as a lossless PNG |
| `python3 tools/bloodpod.py user-test` | Run the built-in user program, check preemption and fault recovery, and return to Home |
| `python3 tools/bloodpod.py restart` | Request a watchdog restart into the picker |

If the USB node is root-only, run the command as `sudo python3 -I tools/bloodpod.py log`
or substitute the desired operation. Restart needs a responsive kernel and
drops the in-memory log. Capture it first. Once U-Boot returns, use the
usual deployment command. No host command changes the picker's default.

Run [storage identification](../internals/01_architecture.md#nand-identification)
with playback and user tests idle. It reads manufacturer and configuration
bytes only. Unknown parts get no geometry estimate.

For read-only page diagnostics, keep the N72 iOS 4.2.1 FMSS program zero
(`read.seq`) outside the repository. Boot with
`make deploy TOUCH_DIR=../bloodpod-device-backup/touch FMSS_DIR=../bloodpod-device-backup/storage`.
The private builder checks the program and keeps write protection asserted.
The ordinary and touch-only images reject page reads.

`nand-page CE ROW` takes chip select 0 or 1 and a physical row from 0 to
1048575 on that chip. A block spans 128 rows. The report distinguishes
blank pages, matching reads and failures. Only checksums, status and
recognized metadata fields reach the host. A decode failure can indicate
a mismatched ECC layout. Storage diagnostics leave boot flash alone.

With the same private image, run `partitions` to check the
[primary GPT](../internals/01_architecture.md#read-only-partition-map).
On the test iPod, expect 713,031,680 bytes for System and 7,334,961,152
for Data. An interrupted scan can be started again. A dirty YAFTL record
or invalid checksum stops the scan without attempting a repair.

With this image, **Files** opens on System. Tap **DATA**, **RAM** or **SYSTEM**
at the volume root to cycle between read-only System, read-only Data and
writable RAM. To check System, open **Applications**, tap **Next**
then **Prev**, and tap **Up** to return to the same page of System.
Red folders open. Highlighted `.app` and `.bplm` files load straight from NAND:
tapping a `.app` stages and installs it onto Home through `load_app`, and
tapping a `.bplm` streams it directly into `TINY LLM`'s resident 82 MiB Arena
(~4.0–4.5 MiB/s with full double-read verification) and opens `TINY LLM`.
Gray entries are unavailable. The
[directory browser](../internals/01_architecture.md#system-directory-listings)
omits dot names and NUL-prefixed metadata. It shows up to 20 characters
and substitutes a question mark for unsupported glyphs. Home cancels a
scan. After a directory read error, reopen Files to start over.

Tap a red document to read it. **Text** wraps printable ASCII, tabs and
line breaks. Other blocks show **Hex** with printable characters alongside.
The two numbers give the end of the visible page and total file size in
bytes. Use **Next** and **Prev** to page through the file. **Up** returns
to the same folder page, including after a file read error. On the test
iPod, check text with `/kloader/boot.cfg` and hex with `/bin/cat`.

For a visible recovery check, open System or Console before running
`user-test`. Look for `User read blocked` with nonzero preemptions and
iterations. The deliberate read of a kernel word should report exception 7.
Confirm Home appears and `timer` still responds. The test refuses to start
in polling mode.

For a root-only USB node, use `sudo python3 -I tools/bloodpod.py screenshot - > build/screen.png`
to write the PNG as your user. The screen keeps updating during transfer.
A new capture replaces the previous one, so run one at a time. Screenshots
require a responsive kernel. Photograph a halted panic screen instead.

Run `gpu --triangle` between screenshot downloads. It replaces the saved
capture and leaves the display alone. Expect 1,152 red pixels, zero
mismatches and the original clock gates. Use `--triangle -` to send
the PNG to stdout. The probe time includes reset and setup, and excludes
triangle validation and USB download.

Run `gpu --bench` with the display awake for results under normal scanout
load. Finish screenshot transfers first. Each row reports five samples as
median microseconds. **GPU draw** includes command generation, submission
and waiting for completion. **GPU with setup** also includes clock changes,
resets, mapping and cleanup. CPU and GPU timings exclude preparing the
input, comparing pixels and USB transfer. These are individual operations,
so the draw column only estimates the cost with an already configured GPU.

`exact` means the RGB values match the CPU. `rounded` counts pixels where a
background channel of 255 became one level brighter than the CPU result
during tinting. Other differences, including changes to padding, stop
the benchmark. Neither GPU command changes the live renderer.

Use `display` alone for the latest paint timings. Paint time excludes the
wait for the panel. The flip rate counts new images, so an untouched Home
screen should average about two flips per second. Drag on Console to
measure sustained updates. The benchmark reports medians of five runs
and reuses screenshot memory. Finish any screenshot download first.

After pressing Power, allow half a second for shutdown. Expect
`display --seconds 3` to show `Panel asleep`, `fault 00` and zero
paints and flips. The backlight reading alone cannot confirm panel sleep.
Screenshots return the last submitted frame. Wake with Power or Home
and check that the panel returns to `active` and flips resume. Check
the panel itself for a red logo on the left and no wrapping at either
edge. Screenshots read the framebuffer upstream of the display link.
A panel fault persists until reboot. Save the full `display` line
before restarting.

`memory` reports bytes. Available space adds the unused portions of
the 3 MiB image and 8 MiB work windows. Each must fit independently.
SVC is the foreground stack. Peaks estimate the deepest word written since
boot, including the diagnostic request itself. Untouched space in a stack
frame can make the estimate low. The panic stack should read zero while
USB is running. The three privileged guard pages account for 12,288 bytes.
BSS includes both page tables, seven package slots, the user workspace,
its stack and guard, USB transfers, the RAM disk and both display buffers
for drawing and screenshots.

In `mode=idle`, expect about 1,000 waits per second with the backlight on.
After screen sleep the base rate drops to 125 per second. Brief periods
of fast polling during battery sampling and USB transfers raise that average.
The two initial probe interrupts count toward `irqs` only. Both counters wrap
at 32 bits. Modes `timeout`, `missed`, `unexpected` and `stuck` mean the kernel
fell back to polling. Capture the latch and counters before restarting.

Run `idle` for 1–60 seconds while awake and again after `brightness` reports
`asleep`. Neither request wakes the screen. The wait percentage includes
the hardware settling loop after each interrupt. It measures time outside
normal foreground work. Measuring electrical power requires a current
meter because the battery monitor reads voltage only.

`timer` and event times are 32-bit Timer F microseconds. `frames` counts valid
data reports and `errors` counts rejected replies, including retries. A burst
logs its first failure, powers of two, the sustained fault and recovery.
`irq` samples the physical line at query start and reply. Low means ready.
`gap` measures time since the previous transaction group ended. `elapsed`
runs from the start of the query to the event. `len_reply` is the full
16-byte length response. The log omits coordinates and calibration data.
A screenshot includes anything visible, including live touch coordinates.

### Named RAM files

Every build has **Files** on Home. Use a trusted USB host to manage up to
12 files in one directory. The disk holds 768 KiB in 4 KiB blocks, up to
256 KiB per file. Names are case-sensitive and accept 1–20 ASCII letters,
digits, underscores, hyphens or dots, with no leading dot.
**Restarting clears the disk.** A USB disconnect preserves it.

```sh
python3 tools/bloodpod.py ram create draft.txt
python3 tools/bloodpod.py ram put README.md draft.txt
python3 tools/bloodpod.py ram rename draft.txt readme.txt
python3 tools/bloodpod.py ram ls
python3 tools/bloodpod.py ram get readme.txt build/copy.txt
cmp README.md build/copy.txt
python3 tools/bloodpod.py ram rm readme.txt
```

Tap a document to preview it. Changing the RAM directory closes an open
RAM preview and refreshes the listing. `ram put` creates or replaces one
file using the upload below, so it also replaces the published buffer
and dismisses any pending **Play Sound** offer. Other named files stay
intact. Use `-` for standard input or output in place of the local path.

### Transfer data in RAM

Use a trusted host. BloodPod holds one published file of up to 256 KiB and
one upload in progress. The bytes have no filename on the iPod. The kernel
never executes them or saves them to flash. Restarting clears both slots.

```sh
python3 tools/bloodpod.py put build/kernel.raw
python3 tools/bloodpod.py transfer
python3 tools/bloodpod.py get build/roundtrip.bin
cmp build/kernel.raw build/roundtrip.bin
```

After a USB reset, disconnect or Ctrl+C, rerun the same `put`. The host resumes if the
length, CRC32 and received prefix match. A different upload replaces the
unfinished one. Until the iPod verifies the entire upload, `get` still reads
the previous file. It checks the download CRC32 before opening the output.

For a root-only USB node, keep file access under your own account with
`sudo python3 -I tools/bloodpod.py put - < input.bin` and
`sudo python3 -I tools/bloodpod.py get - > output.bin`. Shell redirection
truncates the destination immediately, so use a fresh output path.

### Built-in speaker

Leave the headphone jack empty. The jack and speaker share the codec output.
Each `play` command replaces the published RAM file. Use `python3 tools/bloodpod.py`
with one of these commands.

| Command | Effect |
| --- | --- |
| `play --silent` | Run a zero-filled DMA check with the amplifier disabled |
| `play --tone` | Load a 2.7-second 375 Hz hum with half-second fades |
| `play clip.pcm` | Load raw 24 kHz stereo signed 16-bit little-endian PCM |
| `audio` | Read the current phase or last result, codec ID, frame count and DMA time |

Use an even number of stereo frames, up to 65,536 frames (256 KiB).
Tap **Play Sound** on Home to play once. Tap again after playback to repeat.
A USB tap cannot start sound. A new upload replaces the clip and a restart clears it.
A completed transfer confirms DMA and shutdown. Check the sound by ear.

### Drive the shell over USB

Use a trusted host while BloodPod is running. Each gesture prints the
resulting screen, including the power menu or restart prompt. Starting from Home,
the drag below cancels when it leaves System. The tap opens Console.

```sh
python3 tools/bloodpod.py screen
python3 tools/bloodpod.py drag 86 290 234 290 --ms 350
python3 tools/bloodpod.py tap 234 290
python3 tools/bloodpod.py press home
python3 tools/bloodpod.py tap 86 290
python3 tools/bloodpod.py screenshot build/system.png
python3 tools/bloodpod.py press power --ms 2200
python3 tools/bloodpod.py press home
```

Coordinates use screenshot pixels from (0, 0) through (319, 479).
Buttons are `home`, `power`, `volume-up` and `volume-down`. Taps and
presses default to 80 ms and accept `--ms` from 1 to 1500 (2500 for Power).
Drags default to 350 ms and accept up to 10000 ms. Only one gesture can run at once.
Physical input takes priority. A lost host cancels the gesture within
two seconds (three for Power). Use `restart` for a reset. USB input can
open or cancel the prompt but cannot confirm it.

These commands exercise the shell on either FIT. Use physical controls
to test button debounce or the touchscreen controller.

### Touchscreen RAM test

For the test iPod, keep its [Z2F53,1 firmware and calibration](https://github.com/n72-linux/n72-linux/blob/main/docs/hardware/display-and-touch.md#multitouch-zephyr2)
together outside the repository as `z2-n72.bin` and `z2-n72-cal.bin`. Use the
calibration from that same unit. With Python 3.9+ and U-Boot waiting, run
`make deploy TOUCH_DIR=../bloodpod-device-backup/touch`. This resets the touch
controller and loads its volatile memory. The private FIT is built under
`/tmp` and removed after the transfer. Plain `make deploy` omits both files.

Tap the **Console** tile. The display row changes to `touch`. Look for `ready`,
then move one finger across the panel. X should increase to the right and Y toward the bottom.
Lift to return to `ready`. Hold Home to inspect the last bad touch reply
even after recovery. Releasing Home returns to the launcher.
A prefix of `41` indicates an SPI timeout and `40` a protocol failure.
For `4014` the length reply was rejected. The last four digits show the first
two response bytes. The driver retries and keeps the last error until reboot
or another bad reply.

## Expected display

The square beside BLOODPOD toggles every 0.52 seconds on every screen.
Tap **System** or **Console** on Home. Lift inside the tile to open it.
Dragging out cancels the tap. Tap **Home** at the top right to return.
The physical Home button also returns to the launcher. Volume buttons
have no global shortcut while BloodPod is running.

System shows uptime, timer mode, interrupt count, USB configuration, battery
and touch status. `IRQ idle` means the kernel can wait for timer interrupts.
`polling` indicates the fallback path. USB shows the host's last configuration
since bus reset. It cannot tell whether the cable is still attached.
Touch reports and bad replies correspond to `frames` and `errors` in the USB log.

Tap **−** or **+** at the bottom of System to change brightness. Each red
segment represents 24 levels. The setting lasts until reboot. After 30 seconds
without input, the backlight drops to the lowest step if it was brighter.
While dimmed, a touch or button press restores the selected level and still
performs its usual action. After 60 seconds of inactivity the backlight
switches off. Touch or press any button to wake it.

Press and release Power for immediate screen sleep. This blocks touch,
volume keys and Deck updates from waking the display. For either kind of
sleep, Power resumes the current app and Home wakes at the launcher.
Release the wake gesture before using a control. USB gestures behave the same way.
Diagnostics and screenshots remain available without waking the screen.

The battery row refreshes about every two seconds. Millivolts show the latest
reading. The percentage averages up to four estimates with a correction for
load on battery power. Charging and battery age can still affect it. The power row
uses the power chip's own status. `USB idle` means USB power is present
and the charger reports no active charging. `USB timeout` is a charger
timeout. A failed reading shows `unavailable` until the next valid sample.

In the console, TIMER F shows the raw
hexadecimal microsecond counter sampled at redraw. BUTTONS shows the debounced
key mask in hex. Volume Up, Volume Down, Power and Home set bits 0 through 3
respectively. Release all keys after the picker, then press each key separately
and watch its label change from RELEASED to PRESSED.

Hold Power for two seconds and release to open the power menu. Choose
**Sleep**, **Restart** or **Cancel**. Restart asks for confirmation and
clears RAM files and loaded apps. Tap the red **Restart** to return to the
picker. Without touch, hold Power again for two seconds to open confirmation,
then repeat once more to confirm. Release between holds. Home cancels
either screen. A hung kernel still requires a hardware restart.

## Diagnose a failure

If **PANIC** appears, photograph the screen before a hardware restart.
The kernel has halted, so USB commands and the restart prompt are unavailable.
From the repository root, substitute the hex values shown on the screen.

```sh
python3 tools/panic.py BUILD PC [SITE]
```

Omit the last argument when there is no `site` row. The [decoder](../../tools/panic.py)
checks the build ID and reports the code symbol and offset. A Blood site can
also identify an inlined function and its expression number. Expression numbers
are compiler identifiers, distinct from source line numbers. `make deploy`
saves the kernel ELF under `build/symbols/` before sending the FIT. Keep that
directory to investigate older builds. The current ELF also works if its ID matches.

- Inspect the target triple and layout in `build/ir/`. The target supports unsigned
  integer casts and conversions between `u32` and `i32`. A missing runtime symbol needs
  a real board implementation or a change in the calling code.
- Check `readelf -A -l build/bloodpod.elf` for architecture and load ranges.
- On a checksum mismatch inspect `build/frame.xrgb`, `build/marker.xrgb`,
  `build/controls.xrgb` and `build/prompt.xrgb`. With FFmpeg installed, run
  `ffplay -f rawvideo -pixel_format bgr0 -video_size 320x480 -loop 0 build/frame.xrgb`.
