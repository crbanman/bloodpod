# Architecture

## Compiler boundary

The [local patch](../../toolchain/armv6.patch) adds a freestanding ARM1176 target to
Blood 0.0.22. Blood emits 32-bit little-endian ARM IR. Clang must accept the target
without overriding it. The build asks Blood for library exports so the board owns
the entry point. Kernel builds stay strictly soft-float (`+soft-float,-vfp2,-fpregs`),
while user apps pass `BLOOD_CPU=-mfpu=vfp` and `-mfloat-abi=softfp -mfpu=vfp` so
user floating-point code lowers directly to ARM1176 VFP11 (`VFPv2`, `d0..d15`)
instructions while keeping the integer AAPCS32 ABI. The target sysroot seals
integer casts, 32-bit integer/float casts, IEEE-754 bitcasts, and hardware `sqrt`/`abs`
from the pinned source. No host runtime or unwinding support is linked.

Keep the C boundary to integer scalars and slices. The patch refuses by-value C
aggregates. Blood 0.0.22 shares its last OS selection bit between freestanding code
and Wasm. Avoid OS-conditional declarations in the kernel. Host tests can use std
and live in separate `*_tests.blood` files so they stay out of target compilation.

On ARMv6, scalar constants and local structs with a known, non-owning layout
can be used across helpers without an export frame. The compiler treats plain
`u32` calls returning `u32` or void as board functions. They must never enter
Blood, allocate or unwind. Calls with callbacks, variadic arguments or errno
handling still require a runtime. [Board](../../kernel/mmio.blood) binds the
word loads, stores and bounded delay in [startup](../../arch/arm/n72ap/start.S).
Each load or store is a separate opaque call. Drivers supply fixed register
addresses and keep device-supplied data out of address calculations.

## Board handoff

The [N72 U-Boot configuration](https://github.com/n72-linux/u-boot/blob/1af1ab2e64d7fbe9c68362b38b3ee3d6ac0c6084/configs/apple_n72_defconfig)
uses `bootm` at 0x09000000. The [FIT image](../../arch/arm/n72ap/bloodpod.its)
pairs the raw kernel with a minimal [device tree](../../arch/arm/n72ap/n72ap.dts).
The Linux OS tag selects the ARM calling convention. BloodPod ignores the incoming
register arguments and uses a fixed board layout.

The [linker](../../arch/arm/n72ap/kernel.ld) places the image in 3 MiB at
0x08010000 and writable memory in 8 MiB at 0x0a000000. The low window ends
before the loader stack at 0x08400000. The high window starts just past the
16 MiB DFU target and ends below the loader at 0x0b000000.
The loader must leave both windows free and enter in little-endian ARM supervisor
mode with MMU and caches off. [Startup](../../arch/arm/n72ap/start.S) parks on a
mode, endian or control register mismatch before initializing RAM.

The loader owns [panel setup](https://github.com/n72-linux/u-boot/blob/1af1ab2e64d7fbe9c68362b38b3ee3d6ac0c6084/board/apple/n72/display.c).
Before painting, startup checks both display enable bits and the window settings
for a packed 320 × 480 XRGB8888 buffer at 0x0fc00000. Blood receives a slice
length in pixels. [Timer F](https://github.com/n72-linux/u-boot/blob/1af1ab2e64d7fbe9c68362b38b3ee3d6ac0c6084/arch/arm/mach-s5l87xx/s5l87xx-timer.c)
at 0x3c7000b4 measures elapsed microseconds.

## Display

The first draw uses the loader page. After observing two distinct active
[scanlines](https://github.com/n72-linux/linux/blob/3686f9ae59c77f66522c19c97feced80aef50a9a/drivers/gpu/drm/tiny/n72-clcd.c#L37-L47),
[scanout](../../kernel/scanout.blood) alternates it with a private page.
Drain writes before submitting a complete page to CLCD + 0x24. Leave timing
and interrupt registers alone. Screenshots and panic output use the latest
submitted page. USB input reports the logical screen immediately.

Keep polling inputs and USB while waiting for VIDCON1 bits 17–9 to wrap.
Coalesce redraw requests until the old page is free. A submission in the
[last six lines](https://github.com/n72-linux/linux/blob/3686f9ae59c77f66522c19c97feced80aef50a9a/drivers/gpu/drm/tiny/n72-clcd.c#L448-L463)
can miss the latch, so wait through the next active scan. After 50 ms
without observing a wrap, stop switching and draw on the submitted page.

The stack arguments to `paint` are Timer F, the destination's mutable
history, read-only touch and diagnostics slices and uptime in seconds. The
[shell](../../kernel/shell.blood) keeps debounced keys in bits 0–3,
the generic grid slot in bits 4–7, Console and System in bits 8–9 and the
power menu, confirmation page and pressed actions in bits 10–14. Files and
Deck use bits 22 and 29. Bits 24–27 hold the pressed tile on Home and a local key
inside a screen. The screen mask alone selects the foreground. Each page remembers
its own display word plus one (zero means unpainted) and a copy of
the last validated app display list. Compare with that page's last
draw so skipped updates cannot leave stale rows. Startup supplies
the ARM EABI byte fill that Clang uses for padded console rows.

USB request 0x68 at index 0 returns ten little-endian words. These are paint count,
last and peak paint time, last layout and partial times, observed flips,
last wait, mode (0 single, 1 double, 2 stalled), submitted bank and Timer F.
Times are microseconds. Request 0x69 returns one elapsed time for a full
fill, full copy or centered 64 × 64 fill (index 0, 1 or 2). The destination
is screenshot RAM. This invalidates the capture but leaves its ID counter
and the visible pixels untouched.

### MBX Lite

The CPU paints shell and 2D app pages, while standalone fullscreen apps with
the `Gpu` grant (`USE_GPU = 2048`, requiring `Frames` and `Fullscreen`) can
render hardware-accelerated 3D scenes through the PowerVR MBX Lite ISP/TSP
backend ([kernel/mbx_scene.blood](../../kernel/mbx_scene.blood)), and USB
request 0x7e (value 0x4250) still runs the fixed diagnostic [GPU probe](../../kernel/mbx.blood).
Both paths claim all three [MBX gates](https://github.com/n72-linux/linux/blob/3686f9ae59c77f66522c19c97feced80aef50a9a/drivers/clk/clk-s5l8720-gate.c)
together at full clock speed, verify the hardware IDs, reset the core before
and after work, and restore the saved clock gate word before idle can slow the bus.
Partial switching can hang the chip.

For a `USE_GPU` app, user code writes either a v1 scene (`0x33445042`, up to
256 Gouraud triangles in `page[12288..]`) or a v2 Arena scene (`0x34445042`,
requiring `Arena`, up to 1,024 Gouraud triangles and 384 hardware-textured lit
quads plus an optional 128 × 128 linear ARGB8888 texture with 320-pixel row
stride in the app's Arena) via the [Gpu service](../../apps/services/gpu.blood).
While user mode is stopped, `app_result` validates every float bit pattern and
Arena offset in integer math (rejecting NaN, Inf, out-of-range coordinates/UVs,
or depths outside `(0, 1)`). Before `paint`, `gpu_frame` cleans any Arena
texture lines, bins triangles and textured quads across the 40 × 30 (`8 × 16`
px) tile grid into uncached 128 KiB `mbx_work` (falling back to a global object
list if per-tile lists fill), maps ONLY `mbx_work` (32 pages), the currently
off-screen 320 × 480 scanout target (150 pages), and the optional texture (40
pages at GPU VA `0xb7000`) in `MBX_MMU` directory 0 (keeping page 0, trailing
entries, and directories 1–7 invalid), and renders directly into the off-screen
buffer before `paint` overlays the app's 2D HUD commands on top.
Snapshot words 21–22 report explicit hardware status (`0` ok, `1` absent, `2+`
error) and render microseconds so emulated runs never fake GPU success.

After checking the [two power-on signatures and resetting the core](https://github.com/n72-linux/linux/blob/3686f9ae59c77f66522c19c97feced80aef50a9a/drivers/gpu/drm/mbx/apple-mbx-core.c#L566-L619),
install two private GPU page tables. Keep page zero and unused entries
invalid. Drain CPU writes before enabling translation and before submitting
work. Keep the GPU's VIC line masked, poll for fresh completion, acknowledge
it and reset the core before releasing the clocks. USB cannot supply GPU
addresses or commands. No probe maps the live display.

- Index 0 (44 bytes) maps GPU pages 1 and 2 to two 32 × 32 ARGB8888
  surfaces. The fixed [2D copy](https://github.com/n72-linux/n72-gles/blob/main/src/be_mbx.c#L506-L523)
  covers the top-left 16 × 16 pixels. Check the source, copy and untouched
  destination pixels.
- Index 1 (64 bytes) replaces the previous screenshot. The
  [triangle probe](../../kernel/triangle.blood) borrows six pages of its
  workspace for objects and tile lists, a 64 × 64 target and a trailing
  guard. All 32 tiles point to one [object list](https://github.com/n72-linux/linux/blob/3686f9ae59c77f66522c19c97feced80aef50a9a/drivers/gpu/drm/mbx/apple-mbx-job.c#L174-L213).
  Blood supplies three screen-space vertices directly to the rasterizer.
  The GPU clears the background and draws the triangle without vertex
  firmware. After restoring clocks, check the two guard words and every
  RGB pixel against the triangle edges at pixel centers. Only a verified
  frame gets a capture ID. Each word encodes a single pixel for request 0x56.
- Indices 2–12 (64 bytes) run one [timed comparison](../../kernel/mbx_bench.blood)
  in screenshot RAM. Indices 2–5 draw solid quads and 6–9 copy packed
  sprites with the 2D engine. Each group uses sides of 16, 32, 64 and 128.
  Indices 10–12 compare the CPU tint with a [blended quad](https://github.com/n72-linux/n72-ui/blob/5be0b6e88ca1c87a0cefc8e5dffe38b9c0a5c24a/mbx_cmd.h#L61-L86)
  up to the renderer’s 64-pixel limit. Both destinations use a 320-pixel
  pitch. The CPU reference stays outside the GPU map. Compare all RGB
  channels across the full rows and check guard words after clock restore.

All replies start with eight little-endian 32-bit words giving the result,
three gate readings, both IDs, raw revision and elapsed microseconds through
clock restoration. The test unit reports revision zero. The copy appends
initial, completion and acknowledged status. The triangle appends completion
status, center and corner RGB, mismatch count, capture ID, word count,
accent pixel count and acknowledged status. Benchmarks append the three
copy status fields, CPU and GPU draw microseconds, the last differing CPU
and GPU colors and the number of differences seen. Result 17 identifies
the saturated-channel rounding described in the [diagnostics guide](../operations/00_development.md).
Result 16 stops at the first unexplained difference.

## RAM and stacks

The [board description](../../arch/arm/n72ap/n72ap.dts) declares 128 MiB,
including a reserved low page and framebuffer. The two linker windows hold
the static kernel image and fixed work buffers, while unused space inside
each window and guard regions around the low page and framebuffer remain
unmapped. The loader copies only the low image. Both FIT variants reserve
the full touch buffer. The high window splits CPU-only BSS (diagnostics,
shell state, RAM disk, app overrides and the physical allocator bitmap)
from a page-aligned `.dma` region holding the 600 KiB back buffer, 600 KiB
screenshot/MBX workspace, two 256 KiB transfer buffers, USB packet buffers,
NAND DMA buffers, audio links and MBX page tables. Each 48 KiB translation
table supports up to 32 distinct 1 MiB coarse regions, including device
mappings.

After validating the display, startup fills the stacks, installs the
vectors and calls [Blood](../../kernel/pages.blood) to build the base kernel
map using [ARM1176 extended small pages](https://documentation-service.arm.com/static/5e8e294efd977155116a6ca3#page=329)
and 1 MiB sections. Domain zero checks permissions. The base map (ASID 0)
gives the built-in isolation probe access to the 4 KiB probe/return stub page,
its static 64 KiB workspace and 16 KiB descending stack (separated by a 4 KiB
unmapped guard, all tagged `nG=1`), while leaving the 256 KiB `app_slot`
virtual range unmapped. All other mappings require privilege. Only text is
executable. Text, constants, touch data and the base table are read-only.
Startup invalidates both caches before enabling them. Code and its literal
pools, CPU-only BSS, the three privileged stacks, user workspaces/stacks and
the managed physical RAM pools are write-back cacheable. Keep the CPU's
write-back data private. The map leaves page tables, framebuffers and all
`.dma` buffers (USB, NAND, audio and GPU) uncached. Only the register pages
used after startup are mapped, with strongly ordered accesses. DMA still uses
physical addresses and is outside CPU protection.

Outside the linker windows, [the physical allocator](../../kernel/phys.blood)
manages 111 MiB (28,416 × 4 KiB pages) across two 1 MiB-aligned pools:
28 MiB at 0x08400000–0x0a000000 and 83 MiB at 0x0a800000–0x0fb00000,
leaving the 1 MiB below the framebuffer unmapped as a guard. Both pools
are identity-mapped with privileged, execute-never, write-back 1 MiB
section descriptors (zero coarse tables). Contiguous allocations support
power-of-two page alignment (including 16 KiB for ARM1176 L1 tables and
1 MiB for section arenas) and never span the gap between pools.

Startup checks translation, both caches and extended descriptors
before initializing the physical allocator and starting the timer. A
rejected map parks with status 6. Each descending stack has an unmapped
4 KiB page below it. Accessing one raises a data abort with the faulting
PC and address. A large stack adjustment can still skip the entire guard.

USB request 0x57 index 0 returns 56 bytes. [Blood](../../kernel/memory.blood)
copies the linker's byte counts and scans each stack from its low end
while interrupts are masked. Only sizes and peaks leave the device.
Index 1 returns 44 bytes with managed pool totals, usage, peak, allocation
count, pool bounds, cached BSS vs uncached DMA byte counts, and the hardware
VFP11 `FPSID` register captured at startup. Index 2
runs a bounded read/write/free probe across both pools and returns 24 bytes.

## Timer interrupts, deadlines and the event loop

[ARM1176 startup](../../arch/arm/n72ap/irq.S) points VBAR at a 32-byte aligned
vector table in the kernel and reserves a separate IRQ stack. The low page
stays untouched. Fatal exceptions use the panic path below.

The [timer driver](../../kernel/timer.blood) uses [channel 5](https://theapplewiki.com/wiki/S5L8720/Hardware_-_Timers)
at 0x3c7000c0, separate from U-Boot's Timer F at 0x3c7000a0. It unmasks only
[IRQ 7 on VIC0](https://github.com/n72-linux/linux/blob/3686f9ae59c77f66522c19c97feced80aef50a9a/arch/arm/boot/dts/samsung/s5l8720-n72.dts#L264-L285)
and clears only the channel's compare bit in the shared latch. Two timed
probes must deliver successive interrupts before the first wait.

Between polls the core waits for an interrupt with IRQs masked so an arrival
just before the wait still wakes it. After the [N72 settling delay](https://github.com/n72-linux/linux/blob/3686f9ae59c77f66522c19c97feced80aef50a9a/drivers/cpuidle/cpuidle-s5l8720.c#L161-L180),
assembly briefly unmasks IRQs. Exception return masks them again before the
driver loop resumes. A second compare during acknowledgement gets one
more clear and shares the same tick event. A missing, unexpected or stuck interrupt during dispatch
disables the tick and leaves polling available. The wait itself has no second
wake source if the timer stops. USB, buttons and touch still use polling.
Back-to-back SPI transfers skip idle. Ticks can coalesce, so elapsed time
always comes from Timer F.

[Idle policy](../../kernel/idle.blood) switches channel 5 from 1 ms to
8 ms only after confirmed backlight shutdown. Probe the first long interval
with a 10 ms timeout before depending on it. Keep the fast tick for PMU
sequences, touch delays, user slices and 50 ms after transfer activity.
The timer stays the wake source, so a sleeping screen can add up to one
long interval before the foreground sees input. USB stays clocked.

For a long wait, sample the [peripheral gates](https://github.com/n72-linux/linux/blob/3686f9ae59c77f66522c19c97feced80aef50a9a/drivers/cpuidle/cpuidle-s5l8720.c#L28-L46)
with IRQs masked. Keep full speed when storage, graphics, video decoding
or the audio coprocessor is clocked. TV output caps the divider at two,
display and USB at five. [The wait loop](../../arch/arm/n72ap/irq.S)
changes only CLKCON0 bits 0–3, starting from a divider of one. Restore
the saved word after settling and before IRQ dispatch. A failed readback
disables further divider changes. Leave peripheral gates and voltages alone.

USB request 0x67 returns 15 little-endian words. The first five are Timer F,
timer mode, interrupt count, completed waits and cumulative microseconds
around WFI including the settling loop. Next are CLKCON0 before slowdown
and gate registers at offsets 0x48, 0x4c, 0x58, 0x68 and 0x6c. The last
four are tick period in microseconds, last selected divider, divided waits
and clock fault (0 for none, 1 on entry, 2 on restore).

The [foreground scheduler](../../kernel/schedule.blood) accumulates Timer F
deltas into monotonic microseconds. Each job has one fixed deadline slot.
The marker follows 524,288 µs boundaries from startup and skips missed
edges in a single turn. A touchscreen settling delay starts after the
transfer and defers only the next touch poll. The loop still checks
buttons and USB and can idle until the next tick. When the deadline
expires, the loop polls again before sleeping. Individual SPI transfers
and USB initialization remain synchronous.

After the startup probes, each acknowledged timer interrupt posts a tick to
the [event loop](../../kernel/events.blood). The foreground samples button
and touch changes and drains the four-entry FIFO with IRQs masked. It paints
only changed controls and rows. A full queue keeps older events, so the next
turn compares inputs with the last values dispatched. Physical buttons in
the power menu and USB restart requests bypass the queue.

The [input router](../../kernel/input.blood) translates samples into button
presses and releases, touch down, move, lift and cancellation. A button
change takes priority over a simultaneous touch. The system reserves Home,
Power and the [power menu](../../kernel/restart.blood). Volume keys have
no shell action. The foreground stops receiving input while the menu
is open. Home acts on release so Console can show held buttons.
A tap starts inside the painted control. Allow four pixels of drift
beyond its edge before cancelling. Restart confirmation stays strictly
inside the red button throughout.

## User execution

[System](../../apps/system/main.blood), [Console](../../apps/console/main.blood),
[Flux](../../apps/flux/main.blood), [CPU Stats](../../apps/stats/main.blood),
the [GPU dashboard](../../apps/dashboard/main.blood)
and installed apps each run in their own resident [address space](../../kernel/space.blood)
allocated from `phys_pool` with a unique ARM1176 hardware ASID (`1..255`; ASID `0`
belongs to the kernel base map and built-in isolation probe). The read-only boot
bundle starts with one word offset per app followed by the unpadded packages.
Each accepted replacement or install also saves a privileged RAM copy for
recreation after a fault. When an app is opened for the first time, the
[foreground loop](../../kernel/foreground.blood) allocates its private L1/L2
tables, code pages, 64 KiB workspace, 16 KiB stack and optional multi-MiB arena,
then reuses that resident space across subsequent app switches so workspace and
arena state persist until the app is replaced, removed or faults. Only one app
executes at a time, and the shell retains navigation and restart.

The [registry](../../apps/registry.json) binds each bundled package and entry
symbol to a USB tag, a shell route and a set of services. The ordered
Home list supplies the label, icon and action for each tile. Painting
and hit testing share the same geometry. The Stats shortcut forwards
the same action as tapping Stats in Deck.
The [build](../../tools/registry.py) checks the `needs` of each app's
`update` function using `blood show --sig`. It generates the
[kernel table](../../kernel/registry.blood) and packs the boot slots in
the same order. Keep the generated table in the tree for standalone
`blood test`. The kernel uses its own table for input snapshots,
drawing bounds and requests. A USB replacement inherits its slot's
grants for the duration of this boot.

The dispatcher keeps the kernel continuation on the supervisor stack.
At startup, [boot code](../../arch/arm/n72ap/start.S) grants CP10/CP11 access
in `CPACR`, records `FPSID`, and leaves `FPEXC.EN` cleared so kernel execution
remains hardware-enforced integer-only. Before entering user mode, the
[dispatcher](../../arch/arm/n72ap/user.S) enables `FPEXC.EN` and loads `d0..d15`
and `FPSCR` from `user_vfp_context` (zeroed with RunFast `DN|FZ = 0x03000000` on
fresh calls so ARM1176JZF-S VFP11 flushes subnormals in hardware without bounce
traps and never leaks registers across apps). On user preemption, the timer
handler posts a tick and the dispatcher saves `r0..r14`, `PC`, `CPSR`, `d0..d15`,
and `FPSCR` in privileged RAM (converting any pending `FPEXC.EX` into a contained
user fault) before clearing `FPEXC.EN` on return to kernel mode.
After polling devices, the kernel briefly unmasks IRQs before draining
the event queue. This services a tick latched during painting or I/O
without charging it to an app that has yet to resume.
USB, touch and events run before
the next slice. Only the bundled versions of Console and System may
run in polling mode after the initial timer timeout. Uploaded apps
require a working IRQ.

The apps share [Blood services](../../apps/services/page.blood) backed
by the first 320 words of the workspace. The kernel freezes inputs for
the duration of a call. Words 320–16383 belong to the app and survive
across calls. They never extend the drawing list or service grants.
Console gets the button mask, filtered touch value, Timer F sample and
touch status in words 0–3. System gets the pressed brightness button,
uptime and released action in words 0, 2 and 3. Words 4–14 report timer,
USB, battery, touch and backlight state.

The generic `grid` route uses the one-based app slot as its screen ID.
For apps with Input, word 0 holds buttons, word 1 carries a tracked
contact in the app area and word 3 signals a completed lift once.
A lost contact alone never authorizes a tap. Timer supplies uptime
in seconds in word 2. Grid apps require IRQ preemption.

Grid apps can add `MultiTouch` to `Input`. Words 7–16 then hold ten stable
slots. Zero means vacant. A contact sets bit 31 and packs portrait x in
bits 16–24 and y in bits 0–8. Read every slot since lifting one finger
leaves a hole. Word 1 follows the first finger until it lifts, then a
remaining finger. Word 3 signals the final routed lift. USB input uses
slot zero. Grid apps without this grant keep words 7–16 for their own state.
On the test N72, motion tracked smoothly with up to five fingers. With
six, the controller sometimes went several seconds between reports.

Grid apps with [Motion](../../apps/services/motion.blood) receive the latest
complete accelerometer reading at entry. Word 17 packs signed X, Y and Z
bytes from low to high with bit 31 set. Zero means waiting and 1 means
unavailable. Word 18 holds Timer F microseconds at completion or zero
without a reading. New readings request a turn even without `Frames`.
Apps without the grant retain both words for private state. The service
and USB tool convert sensor bytes to portrait coordinates in thousandths
of a g. Positive X points right, positive Y toward Home and Z reads
about −1000 with the screen facing up.

Grid apps with `Frames` also receive Timer F in microseconds, the observed
flip count and the last paint duration in microseconds in words 4–6.
Each submission lets the app prepare the next frame while the controller
latches the current one. Input can still request an update. Suspend
animation during display sleep and wake so a long paint cannot delay
panel commands. A USB trial still gets its first call while dark.

Both Deck apps use the [telemetry service](../../apps/services/telemetry.blood).
CPU Stats receives the latest CPU, RAM and temperature sample in word 0,
availability in word 4 and the count and 48 CPU readings in words 9–57.
The kernel collects this history while other screens are open and clears
it on disconnect. Stats has no input or timer grant. The GPU dashboard
gets load, temperature and power in word 0, memory in word 1, uptime in
seconds, a tap and a sample flag in words 2–4. It maintains its own history
in words 9–57 so Hold can freeze the chart. A newer sample can replace
a pending one.

The return stub issues an SVC. Only that site can submit the list at
word 64 (count, then up to 255 commands). Each word packs x and y in
bits 0–8 and 9–17, palette in 18–20, primitive in 21–23 and glyph or
column height in 24–31. Before repaint the kernel checks every command
against the app's bounds and retains a private copy. Grid apps can draw
normal and reverse-video glyphs on rows 3–21. Console and System use
rows 3–14. System can also draw buttons, labels and meter segments
in its brightness row.

The `Fullscreen` grant replaces the header, blink marker and touch Home
button with a 320 × 480 app surface. Physical Home and the power menu
retain priority. Each submitted list repaints that surface from scratch.
Glyphs can use any pixel origin that fits. Rectangles use kinds 1, 2
and 4 with width minus one in bits 24–27 and height minus one in 28–31.
Kind 2 scales width by 16 and kind 4 scales height by 16. The service
splits larger fills across commands within the same 255-command limit.

The [landscape layers](../../apps/services/landscape.blood) present a
480 × 320 surface with Home on the right. They map physical contacts to
`(y, 319-x)` and rotate rectangles before submission. The kernel draws
kind 5 glyphs clockwise in 16 × 10 physical pixels. Kind 6 blends a
palette color equally with the pixels beneath it, sizing both axes in
four-pixel units. Both kinds encode the palette index plus one so they
cannot collide with a layer header.

Grid apps with `Frames` can prefix the list with a layer header and
n samples. The default viewport is a 256 × 256 square at (32, 122). Framed apps
can use caption rows 3–4 and 19–21 around a layer. Fullscreen apps
can overlay it anywhere. The header stores n in its high byte. The low
24 bits select one format.

- [Vectors](../../kernel/vector.blood) use `0xe00000`. Each word packs
  x0, y0, x1 and y1 from low byte to high.
- [Density fields](../../kernel/field.blood) use `0xc00000`. Up to 128
  samples encode quarter-pixel x and y in bits 6–15 and 22–31, with
  falloff in bits 0–3.
- Fullscreen apps can use `0xc00001` for up to 192 samples across the
  entire 320 × 480 panel. Coordinates use bits 5–15 and 21–31 for
  quarter pixels. The low four bits still select falloff. The kernel
  clips the contributions and paints every pixel before drawing overlays.
  [Flux](../../apps/flux/liquid.blood) runs the simulation in user mode
  with Q9.7 positions, signed velocities and a 32-pixel spatial grid.
  It advances in 120 Hz steps using elapsed frame time, with a maximum
  of four steps per call. A pause of 100 ms or longer clears the time
  credit and contact history so wake cannot fling the pool.
- A mixed layer uses `0xa00000 | points`. The first 1–96 samples form a
  density field with extra shading for deep pools. The remaining 0–64
  samples draw foreground segments over it.

All three density formats accumulate on a four-pixel lattice, saturating
at 65535 per cell. The kernel renders one strip at a time in an 81 × 41
array of 16-bit samples on the supervisor stack. Each strip includes the
next edge for interpolating density and slope at every pixel. A 751-entry
table holds four palette indices per density. The slope selects the
shadow, base, rim or highlight index for each pixel.

For framed text each scanout page refreshes only changed rows when
geometry and styles match. Both charts can draw inside the panel. Only
the GPU dashboard can draw inside the Hold button. The MMU denies access
to scanout, devices and kernel state. A fault, invalid list
or eighth preemption returns to Home for Console and System or the Deck
grid for the dashboard.

The same SVC submits word 63 (`0` for no request, `1` for dimmer, `2` for
brighter, or `3` for cooperative compute continuation). Blood `needs`
declarations describe service use. The
[kernel](../../kernel/system.blood) enforces access after validating
the whole list. Only foreground System with the power menu closed
can request a brightness step. The direction must match a completed tap saved in
privileged memory for this call, even across preemption. Returning
consumes the tap. Foreground apps with `Frames` (after their initial trial frame)
may submit `3` (`REQUEST_CONTINUE`) to skip redundant scanout/VSync WFI waits
and resume their next compute slice as soon as the event loop has serviced
touch, USB and audio. A denied request stops the app with code 12 and
discards its frame.

The [app linker](../../arch/arm/n72ap/app.ld) emits a word-aligned image
of up to 256 KiB. Its eight little-endian words are `BPA1`, ABI 2,
base 0x08012000, image bytes including header, entry 0x08012020, 16384 slice
words, an app tag (zero for the dashboard, `CON1` for Console, `SYS1`
for System, `CPU1` for Stats or `FLX2` for Flux) and a reserved zero.
Flux changed tags because its new input grants overwrite words used as
private state by older `FLX1` images.
The [loader](../../kernel/app.blood) also accepts ABI 1 with exactly
320 words. The dispatcher passes the checked length to the entry point.
The loader checks the published transfer ID, length, header and CRC32
before copying the image and clearing the rest of the privileged,
execute-never staging window.
CRC32 detects corruption. The tag identifies the app.
Only trusted hosts may supply code.

[Standalone installs](../../kernel/install.blood) use `BPA2` with the same
ABI and entry. Word 6 is a unique four-byte uppercase alphanumeric tag.
Word 7 requests Display (1) and optionally Input (2), Timer (4),
Frames (64), MultiTouch (128, requires Input), Fullscreen (256), Motion (512),
Arena (1024, with requested size `1..82` MiB in bits 16–22; `0` defaults
to 1 MiB), Gpu (2048, requires Frames and Fullscreen), Audio (4096,
requires Frames and Input) and Surface (8192, requires Frames, Fullscreen
and Arena). Apps with [Arena](../../apps/services/arena.blood) receive a
private, execute-never, write-back cached 1 MiB-section mapping starting at
virtual `0x40000000` (with base and byte length in snapshot words 19–20;
apps opting into `arena_slice` enter through a 4-instruction
`app_arena_trampoline` in [app.S](../../arch/arm/n72ap/app.S) that reads words
19–20 and passes the Arena as a bounds-checked `[u32]` slice to `main`).
The size includes a 56-byte trailer with a space-padded 12-byte label
(ten visible characters) and eleven 32-bit icon rows (bit 10 on the left).
The kernel validates the metadata and selects a matching or free slot
after the bundle. Four slots have RAM backing only.
On first-frame acceptance the shell publishes the icon and grants,
invalidates both Home histories by revision and returns to Home.
Removing a tag revokes its route, grants and resident address space,
returning all physical pages to `phys_pool`. Reuse replaces the header and
payload. Bytes past the declared length stay unmapped.

Each [AppSpace](../../kernel/space.blood) clones the kernel's base L1 table
(leaving global kernel mappings `nG=0`) and maps its own code (`APP_BASE`,
leaving unused trailing pages unmapped), workspace (`user_data`), stack
(`user_stack`, separated by the unmapped `user_guard`) and optional arena
(`0x40000000`) with `nG=1`. Before first execution, the kernel cleans D-cache
by MVA for the app's code and page tables (since ARM1176 page walks and I-cache
do not snoop D-cache) and invalidates I-cache and that ASID's TLB entries.
The [dispatcher](../../arch/arm/n72ap/user.S) switches `CONTEXTIDR` and `TTBR0`
around each user slice per ARM1176 TRM 6.5.2 without flushing caches or other
ASIDs. USB reloads stage into a separate trial slot (`TRIAL_SLOT`); a failed
first frame frees only the trial slot and leaves the existing resident space
intact. USB request `0x79` index `2` returns 56 bytes listing resident slots,
ASIDs, code pages, arena MiB and generations.

The [isolation probe](../../kernel/user.blood) runs on request in place of
an idle wait and takes priority over the foreground app. After a tick observes
progress the kernel sets the stop flag. The resumed program attempts a
protected read of `boot_status`. Success requires a
read permission fault at that instruction and address. Other synchronous
user faults also return to Home and are reported as failures. The test
stops after eight preemptions or a million iterations. There is no
general task scheduler.

## Fatal faults

Once startup has verified the display and installed the vectors, the
[panic entry](../../arch/arm/n72ap/panic.S) saves the first fault in BSS,
masks interrupts and gives the [renderer](../../kernel/panic.blood) its own
4 KiB stack. Before rendering, the handler stops active audio without I²C.
A second fault parks immediately. The renderer uses only RAM
and the framebuffer. Uptime counts whole seconds through the last event
turn, assuming turns stay less than one Timer F wrap apart.

Blood traps keep boot status 2. PC points to the ARM call into the trap,
LR is its continuation and site identifies the compiler's trap descriptor.
Unexpected kernel exceptions keep status 5. The handler uses the saved status
to select the interrupted SVC or IRQ register bank. For a supervisor call
from SVC, LR already holds the exception return address. The
[ARM exception offsets](https://documentation-service.arm.com/static/5e9578fe8259fe2368e2c274#page=94)
give the instruction address for synchronous faults. For a data abort the
[ARM1176 fault address register](https://documentation-service.arm.com/static/5e8e294efd977155116a6ca3#page=200)
is shown raw. An imprecise abort can leave both PC and FAR inconclusive.

## Buttons and reset

The event loop reads the [GPIO data registers](https://github.com/n72-linux/linux/blob/3686f9ae59c77f66522c19c97feced80aef50a9a/drivers/pinctrl/pinctrl-s5l8720.c#L43-L46)
at 0x3cf00124 and 0x3cf00184, leaving pin configuration to the loader.
[Volume Up and Down](https://github.com/n72-linux/linux/blob/3686f9ae59c77f66522c19c97feced80aef50a9a/arch/arm/boot/dts/samsung/s5l8720-n72.dts#L219-L256)
are active low on pins 74 and 96. Home and Power are active high on 97 and 98.
[Blood](../../kernel/controls.blood) uses four zeroed words in BSS and waits for
50 ms of idle input so keys held through the picker cannot trigger a restart.

A short Power release requests manual sleep. A two-second hold opens
the menu and consumes the release. Each further hold advances one step.
Restart requires a separate confirmation on release. The confirmation
button sits outside the initial tap area so a double tap cannot trigger it.
After confirmation or an acknowledged host restart, startup follows
[N72 U-Boot](https://github.com/n72-linux/u-boot/blob/1af1ab2e64d7fbe9c68362b38b3ee3d6ac0c6084/arch/arm/mach-s5l87xx/s5l87xx.c)
and writes 0x00100000 to [WDTCON](https://github.com/n72-linux/linux/blob/3686f9ae59c77f66522c19c97feced80aef50a9a/arch/arm/boot/dts/samsung/s5l8720-n72.dts#L983-L991)
at 0x3c800000. If execution continues, the CPU parks with status 4.
This requires a running kernel and leaves the boot selection unchanged.

## Accelerometer

[Motion](../../kernel/motion.blood) shares I²C0 with the PMU and audio.
Only a visible foreground app with the grant requests samples. An install
trial leaves the sensor alone. Check the [N72 board address](https://github.com/n72-linux/linux/blob/3686f9ae59c77f66522c19c97feced80aef50a9a/arch/arm/boot/dts/samsung/s5l8720-n72.dts#L764-L782)
0x1d for [LIS331DL](https://www.mouser.com/datasheet/2/389/stmicroelectronics_cd00172345-1206059.pdf)
ID 0x3b before saving and changing CTRL_REG1. Verify 100 Hz, ±2 g
and all three axes, then wait 40 ms. Read X, Y and Z in separate bus
turns behind battery and backlight work. Axes can span sensor updates.
Retry transient errors from X for up to 60 ms after the last reading.
Discard incomplete readings. Restore and verify the saved control byte
on sleep, the power menu or app exit. Restart allows one bounded restore.

## Battery and backlight

[The PMU driver](../../kernel/pmu.blood) uses the D1759 on I²C0 at address
0x73. [N72 U-Boot](https://github.com/n72-linux/u-boot/blob/1af1ab2e64d7fbe9c68362b38b3ee3d6ac0c6084/board/apple/n72/pmu.c)
sets up the pins and controller. Check both clock gates before reading
controller registers. Each foreground turn performs at most one bounded
transaction, with at least 1 ms between transactions and two seconds between
samples. USB and System share the same completed sample.

[Battery sampling](../../kernel/battery.blood) reads the
[USB and charger flags](https://github.com/n72-linux/linux/blob/3686f9ae59c77f66522c19c97feced80aef50a9a/drivers/power/supply/apple-n72-pmu-power.c#L21-L39)
separately. Write ADC control register 0x40 to start a channel 4 conversion
and stop it after success or failure. INT2 clears on read.
Keep unrelated bits in RAM and discard stale completion before starting.
The 10-bit result gives millivolts. Interpolate the
[N72 open-circuit curve](https://github.com/n72-linux/linux/blob/3686f9ae59c77f66522c19c97feced80aef50a9a/arch/arm/boot/dts/samsung/s5l8720-n72.dts#L113-L131)
without pausing charging or changing current limits.

USB idle is the reference for load compensation. The test iPod's drop from
46% to 33% when unplugged implies about 36 mV of sag on this curve. On
battery power, read backlight control (0x31) after stopping the ADC. Add
36 mV for a lit screen or 18 mV for a dark one before lookup, using the
[N72 backlight correction](https://github.com/n72-linux/linux/blob/3686f9ae59c77f66522c19c97feced80aef50a9a/drivers/power/supply/apple-n72-pmu-power.c#L443-L449).
Report the rounded mean of up to four consecutive valid percentages.
Voltage and power flags always describe the latest sample.

Request 0x65 returns five little-endian words for result (low byte 0–4 for
sampling, valid, bus failure, ADC timeout or invalid reading), power flags (USB present,
charging and charger timeout in bits 0–2), millivolts, estimated percent and
attempt count. Failed samples clear voltage and percentage. For a bus failure
the next two bytes of the result identify the I²C step and sampling phase.

[Backlight control](../../kernel/backlight.blood) runs between ADC sequences.
Read the level inherited from [U-Boot](https://github.com/n72-linux/u-boot/blob/1af1ab2e64d7fbe9c68362b38b3ee3d6ac0c6084/board/apple/n72/display.c#L574-L576)
before changing it. Accept levels 1 through 245, following the [N72 driver](https://github.com/n72-linux/linux/blob/3686f9ae59c77f66522c19c97feced80aef50a9a/drivers/video/backlight/apple-n72-pmu-backlight.c).
Dim after 30 seconds without input. At 60 seconds switch off the backlight.
Read [control register 0x31](https://github.com/n72-linux/linux/blob/3686f9ae59c77f66522c19c97feced80aef50a9a/include/linux/mfd/apple-n72-pmu.h#L15-L16)
before the first switch. Accept only 0 (off) and 5 (on). On wake restore
the selected level (0x30) before enabling the light. Verify each write
on the next available turn. A fault or mismatch delays the next read by
two seconds. A failed STOP can follow a successful write, so check the
affected register even if the requested state has changed.

Request 0x66 returns four little-endian words for preferred level, last
verified level (zero while off), mode and fault. Modes 0–4 mean active,
dimmed, asleep, sleep pending and waking. Report asleep only after verifying
control. Faults are 0 for success, 1 for range, 2 for mismatch or 0x100
plus the I²C step for a bus error.

## Display sleep

The [panel driver](../../kernel/panel.blood) follows the
[N72 shutdown order](https://github.com/n72-linux/linux/blob/3686f9ae59c77f66522c19c97feced80aef50a9a/drivers/gpu/drm/tiny/n72-lcd.c#L377-L390)
with power retained. After backlight-off readback, drain any pending
page flip and coalesce redraws. Stop DSI video, send display-off and
sleep-in, wait 120 ms, stop the high-speed clock, disable scanout and
wait 20 ms before disabling CLCD. On the test iPod the stopped flag
appears in VIDCON0 bit 1. Both enable bits must also be clear.

Keep the panel supply and clock gates on. Hold the panel in reset
while asleep. Reserve 3,264 bytes for the active window, controller
settings and three 256-entry gamma tables. Save the window and timing
before stopping video and read the tables with CLCD stopped.

On wake, follow the [N72 bootloader's display sequence](https://github.com/n72-linux/u-boot/blob/1af1ab2e64d7fbe9c68362b38b3ee3d6ac0c6084/board/apple/n72/display.c#L491-L545).
Reset CLCD and DSI, restore the saved settings and cycle the clock
and both data lanes through their ultra-low-power state. Release the
panel reset before starting the high-speed clock and scanout. Resetting
only the DSI queues left the physical image blue and shifted even
when the USB screenshot was correct. Submit the current screen while
dark. Allow 134 ms of video after sleep-out before
display-on and 101 ms more before enabling the backlight. Each step
returns to the foreground loop. A wake during shutdown waits for that
sequence to finish. A timeout records the first failed step, attempts
one restore and prevents further shutdown attempts until reboot.

Request 0x68 at index 1 returns eight little-endian words. These are
phase, first fault (0xff for incompatible initial state), sleep count,
CLCD control, VIDCON0, DSI resolution, clock and status. Phase 0 is
active, 1–5 stopping, 6 asleep and 7–20 waking. The DSI register page
at 0x3d800000 is privileged and execute-never.

Touch, interrupt waits and USB keep running.
After idle sleep any input wakes the screen. Manual sleep accepts only
debounced Power or Home and takes priority over live Deck updates.
Capture wake input before routing. Home also selects the launcher.
Wait for all contacts and buttons to clear before accepting another gesture.

## Built-in speaker

[Playback](../../kernel/audio.blood) shares [I²C0](../../kernel/i2c.blood)
and the PMU transaction deadline. The CS42L58 provides the 24 kHz frame
clock from a 6 MHz reference. Its [headphone outputs](https://github.com/n72-linux/linux/blob/3686f9ae59c77f66522c19c97feced80aef50a9a/arch/arm/boot/dts/samsung/s5l8720-n72.dts#L168-L214)
feed both the jack and the LM48821 speaker amplifier. Check PMU GPIO 2
before setup and output, then every 10 ms during playback. A detected plug
or failed read aborts playback. Polling cannot isolate the jack electrically.

[DMA0 channel 0](../../kernel/audio_dma.blood) streams the published bank
to I²S0 using request 10. Up to 33 linked descriptors carry at most 4,092
halfwords each. Only the final descriptor signals completion. Keep the bank
pinned until DMA stops. If the channel stays enabled after shutdown, reject
new playback and publication until reset. The error and reset paths disable
the amplifier and reset the codec through GPIO even if the bus fails.

Foreground apps with the `Audio` grant (`USE_AUDIO = 4096`, requiring `Frames`
and `Input`) can drive continuous real-time 24 kHz stereo 16-bit PCM output
through [kernel/audio_stream.blood](../../kernel/audio_stream.blood) and the
[Audio service](../../apps/services/audio.blood). Circular streaming programs
two ping-pong PL080 descriptors looping across an uncached 2 × 256-frame
(`10.67 ms` per half) `.dma` ring buffer (`audio_ring`). During active playback,
`audio_poll` tracks `DMACC0SrcAddr` directly to detect half-buffer flips without
waiting for the 1 ms I²C guard, zeroes a missed half on underrun so stale audio
never buzzes, and wakes the foreground app via `audio_stream_check` to refill
the free half at `page[11780..12035]`. Headphone detection (PMU GPIO 2) keeps
the LM48821 speaker amplifier off when headphones are plugged in and triggers a
graceful ramp-down if jack state changes live, on sleep, or on the power menu.
An audio app may also set bit 2 (`bg_keep`) to opt into bounded cross-ASID
background audio multitasking: when another app or Home is in the foreground
and the PL080 ring flips halves, `audio_bg_prepare` / `audio_bg_finish` run a
single-tick ASID-switched refill slice (`page[26] = 1`) in the audio owner's
resident `AppSpace` (stopping only the background stream on any fault or
overrun without disrupting the foreground app). USB request `0x6b` index `1`
reports 32 bytes of stream telemetry (`owner, flags, audible, headphone,
blocks, underruns, status, bg_slices`).

## Touch input

The [N72 board description](https://github.com/n72-linux/linux/blob/3686f9ae59c77f66522c19c97feced80aef50a9a/arch/arm/boot/dts/samsung/s5l8720-n72.dts#L911-L943)
places Zephyr2 on SPI4. Ordinary images leave it alone. The last word of the
raw kernel is zero. For a private RAM boot, [the packager](../../tools/touch_fit.py)
replaces that word with the firmware size and appends 256 calibration words and
the firmware stream in a linker-reserved range below BSS. The FIT covers the
combined bytes with its kernel hash.

[The polling loop](../../arch/arm/n72ap/spi4.S) relies on U-Boot for the touch
power rail and polls active-low GPIO 85 after the first frame. The
[SPI4 driver](../../kernel/spi4.blood) ungates the controller and controls
reset and chip select on pins 86 and 87. The device tree gives interrupt
109. The [pin controller](https://github.com/n72-linux/linux/blob/3686f9ae59c77f66522c19c97feced80aef50a9a/drivers/pinctrl/pinctrl-s5l8720.c#L417-L432)
subtracts 24 to obtain the GPIO number. Polling pin 109 reads a different
line and can cause repeated all-zero replies while the panel is idle. The [mode 3 FIFO](https://github.com/n72-linux/linux/blob/3686f9ae59c77f66522c19c97feced80aef50a9a/drivers/spi/spi-s5l8720.c#L207-L280)
holds 16 bytes. Each received byte replaces its transmitted word in a 1024-word
scratch buffer. Only the larger firmware transfer uses packed bytes and discards
the reply. A timeout deasserts chip select and disables touch polling.

[Blood](../../kernel/zephyr.blood) sequences the [controller protocol](https://github.com/n72-linux/linux/blob/3686f9ae59c77f66522c19c97feced80aef50a9a/drivers/input/touchscreen/zephyr2.c)
one transaction per poll. It checks the boot acknowledgements and interface
limit, then validates length, framing, checksums and finger bounds. Each
finger with pressure on both axes maps to portrait pixels using the nominal
5000 × 7500 surface reported by the test N72 (report 0xd9). Its origin
correction comes from two passes over a 3 × 3 grid. For each tap take
the median pressed position and subtract it from the target pixel center
in sensor units. Add the median differences (+184 X, +286 Y) to signed
samples before clamping and inverting Y. These offsets are empirical for
this device. They leave the controller calibration unchanged. USB input
already uses display pixels and skips this correction.

A zero length means the queue is empty and preserves the last frame.
Match active contacts by controller ID before reusing free slots. A missing
ID or event 7 with both force axes zero releases that slot immediately.
Filter ambiguous pressure drops independently for up to 60 ms. A handoff
between fingers cancels a single-touch gesture outside a MultiTouch app.
After a malformed reply the driver waits 2.5 ms and checks data-ready again.
For alternating reads it discards a stale reply and repeats the same
sequence until a valid frame or idle response arrives.

## NAND identification

[The storage probe](../../kernel/storage.blood) uses the S5L8720 FMSS
controller at 0x38a00000. USB request 0x6c (wValue 0x4250, wIndex 0x4944)
returns four words for result, last chip select and the clock gate register
before and after, followed by eight bytes each from CE0 and CE1. The host
cannot supply commands or DMA addresses. The [direct ID path](https://github.com/n72-linux/linux/blob/3686f9ae59c77f66522c19c97feced80aef50a9a/drivers/block/n72-nand/s5l8720-fmss-debug.c#L15-L70)
uses only Reset and Read ID at address zero, with write protection asserted.
Require both clocks gated on entry. Verify both open before accessing FMSS,
refuse a busy sequencer and restore the gates even on timeout.

The MB test unit matches the [Intel MD516 configuration](https://datasheet4u.com/pdf/988765/JS29F32G08CAMC1.pdf#page=29)
with two 4 GiB chip selects. Each page has 4,096 data bytes and 218 spare
bytes. A block holds 128 pages. The [reference board](https://github.com/n72-linux/linux/blob/3686f9ae59c77f66522c19c97feced80aef50a9a/arch/arm/boot/dts/samsung/s5l8720-n72.dts#L504-L520)
uses 8 KiB pages. Never infer page geometry from the board name alone.
iOS reports 680 MiB for the system and 7,334,961,152 bytes for data.
These are logical capacities. They do not establish physical offsets,
bad-block mappings or the flash translation format.

[Physical page diagnostics](../../kernel/nand.blood) use request 0x6d.
The low 16 row bits go in wValue. The index is 0x4e00 with the CE in
bit 4 and the high row bits in bits 0–3. Require both Intel IDs and
the pinned [read program](https://github.com/n72-linux/n72-linux/blob/2d92a021247752b757a8c6cf9d0ac92f12f5e677/installer/n72_installer/extract.py).
Only the private FIT fills its read-only slot. The builder clears WPB in
the program's select instruction and checks both digests. The kernel
checks its CRC and command operands before enabling clocks.

The [FMSS sequencer](https://github.com/n72-linux/linux/blob/3686f9ae59c77f66522c19c97feced80aef50a9a/drivers/block/n72-nand/s5l8720-fmss.c#L257-L310)
reads two 2 KiB chunks per page. This Intel part uses the iOS 4.2.1
26-byte parity layout (mode 5). The reference board's 13-byte layout
produces decode errors here. Status bit n in bits 0–16 means at least
one sector needed n corrections. Bit zero includes clean sectors.

The kernel starts two buffers with opposite fill patterns and compares
all 4,096 data and 12 metadata bytes after ECC. The 64-byte reply adds
the row, both statuses, data and metadata CRC32s, marker, signature or
FTL type, spare type, vendor and three control block numbers to the probe
header. USB exposes no raw page contents.

The test iPod has a `411C` [VSVFL signature](https://github.com/iDroid-Project/openiBoot/blob/866562fdb1cfd019bcd77885c80fbf0af65d5c15/vfl.c#L134-L181)
and [VSVFL contexts](https://github.com/iDroid-Project/openiBoot/blob/866562fdb1cfd019bcd77885c80fbf0af65d5c15/vfl-vsvfl/vsvfl.c#L5-L36)
with vendor 0x110012. Require both 32-bit checksums before reporting
their fields. FTL type 2 and three type 0x20 control pages with the
[`CX01` header](https://github.com/n72-linux/linux/blob/3686f9ae59c77f66522c19c97feced80aef50a9a/drivers/block/n72-nand/n72-yaftl-core.c#L101-L120)
identify YAFTL.

### Read-only partition map

The [scanner](../../kernel/partitions.blood) advances one physical page
pair per USB request (0x6e, index 0x504d). Value zero starts over.
Reply word 4 gives the next value or zero at completion. The kernel
restores the clocks and returns to the event loop between steps.

[The VSVFL layer](../../kernel/vsvfl.blood) selects the highest generation
on each chip before checking formatted size. Each chip supplies its own
reserve map. The newer of the two records supplies the shared control
blocks. For vendor 0x110012, each stripe alternates chips across the low
and high halves of the array. Each half has 3,904 usable blocks and 192
reserve slots. Apply substitutions on the selected chip before reading.

[YAFTL](../../kernel/yaftl.blood) selects the newest control block and
requires a clean context slot. The directory points to index pages of
1,024 entries each. Check both the range number and the final logical
page number against spare metadata. A dirty map stops the scan.

[GPT validation](../../kernel/gpt.blood) covers the primary header at LBA 1
and the full entry array from LBA 2. Require both CRCs, usable bounds
and ordered, non-overlapping System and Data partitions. A logical block
is one 4 KiB page. USB reports only the translation summary and extents.

### Files and volumes

The [file interface](../../kernel/filesystem.blood) opens a regular file by
directory slot. A handle tracks the volume, entry, length, byte position,
write access and directory version. Seeking stops at EOF. System rejects
writable opens and writes. Reads consume at most one verified System block
per turn. RAM reads and writes can cross noncontiguous blocks.

The [RAM disk](../../kernel/ramdisk.blood) owns 192 blocks of 4 KiB and
12 directory slots with up to 64 blocks each. Check space before resizing,
including the blocks already owned by the file. Every mutation changes
the directory version, invalidating other RAM handles and refreshing the
browser before a stale tap can select a reused slot. Boot clears the disk.

### System directory listings

[Files](../../kernel/files.blood) has its own partition cursor and advances
one verified page pair per foreground turn. USB uses the same DMA buffers
synchronously with a separate cursor. Leaving Files stops the scan. Opening
it again checks the partition map from scratch.

The [catalog reader](../../kernel/hfs.blood) and [extended HFS+ reader](../../kernel/nand_ext.blood)
follow [Apple TN1150](https://developer.apple.com/library/archive/technotes/tn/tn1150.html).
Files stays strictly read-only on NAND and cycles between `System`, `Data` and
`RAM`. `System` requires a clean unmounted HFS+/HFSX volume; `Data` allows a
mounted/journaled volume while rejecting inconsistent headers. Both support
4–64 KiB allocation blocks, multi-extent catalogs (up to 8 inline extents),
4 KiB and 8 KiB B-tree nodes, and the Extents Overflow B-tree for files spanning
more than eight extents. A 1,024-entry (4 MiB) YAFTL index page cache accelerates
sequential logical reads. Files never replays the journal or follows links.

Seek the folder ID and empty name, then follow leaf links while the parent
ID matches. A page holds six visible names. Its next bookmark points to the
first unshown record. The path holds 16 levels including the root and shares
512 bookmarks. Limit each page to eight leaf transitions to bound damaged
chains. Navigation uses catalog IDs even when display names are shortened.

The [file reader](../../kernel/preview.blood) retains the regular file's
data fork alongside each visible name and CNID. Its allocation must fit inside
the volume with disjoint extents (continuing into the Extents Overflow B-tree
when present). Skip compressed files, hard-link placeholders, special files and
resource forks. Tapping a `.app` (`BPA2`, up to 256 KiB) or `.bplm` (`BPLM`,
up to the resident `LLM1` Arena capacity minus 640 KiB) streams it in bounded
16-page double-read-verified bursts (`flash_burst_files`, probing FMSS once per
burst and retrying transient `compare_pages` mismatches up to three times):
`.app` packages stage into the spare transfer bank and pass through `load_app`,
while `.bplm` models stream directly into `LLM1`'s Arena with atomic offset-0
magic publication and open `TINY LLM` on completion.

One private 4 KiB buffer holds a verified logical block. The last block
ends at the file's byte count. Each block starts a new screen and selects
text or hex independently. Prev recomputes line breaks within one block,
so the directory bookmarks remain available even after a failed read.

## USB diagnostics

After touch startup, [Blood](../../kernel/usb_init.blood) brings up
the [N72 PHY](https://github.com/n72-linux/u-boot/blob/1af1ab2e64d7fbe9c68362b38b3ee3d6ac0c6084/arch/arm/mach-s5l87xx/s5l87xx-otg-phy.c)
and resets the DWC2 core. [Assembly](../../arch/arm/n72ap/usb.S) polls
control endpoint zero, bulk OUT endpoint two and bulk IN endpoint one. DMA is
confined to two 64-byte control buffers, a 32 KiB bulk OUT buffer (up to 64
high-speed 512-byte packets per DMA transfer, or one 64-byte packet at full
speed) and a 4 KiB bulk IN buffer backed by dedicated TxFIFO 1 (3 KiB).
This assumes identity mapping and uncached buffers. Clock and controller
setup waits are bounded so the button loop can still run without a host.

[Blood](../../kernel/usb.blood) handles one-packet control requests. The
private test ID is shared. The host checks the product and the `BPOD` v1
signature before sending commands. Any connected host can issue the requests
on a configured device. Use a trusted USB host. The board waits for
the IN status completion before writing the watchdog. A bus reset cancels
the request and clears configuration while preserving recent events.

[RAM transfers](../../kernel/transfer.blood) use two kernel-only, non-executable
banks. Request 0x60 index 0 reports `BPR1`, capacity, published and pending
(ID, length, CRC32) triples, received bytes and prefix CRC32 as little-endian
words. Zero IDs mean empty slots. Request 0x60 index 1 reports the active
bulk burst payload limit (4,080 bytes at high speed, 60 bytes at full speed).
Request 0x61 (vendor OUT, no data) stages one 4 KiB chunk into EP1 bulk IN from
either the active screenshot capture (bit 15 of wIndex clear, 1,024 RLE words
per chunk) or the published RAM bank (bit 15 set, 4,096 bytes per chunk),
stalling if EP1 IN is still active or the ID/chunk is stale.
Request 0x64 reads the published ID in wValue at a 64-byte packet index in
wIndex. Request 0x63 swaps banks only when wValue names the pending upload
and its length and running CRC32 match.

EP2 accepts one DMA transfer at a time so display updates can delay processing
without tying up control requests. Three words (0x4250, length and CRC32)
begin an upload and assign a fresh nonzero 16-bit ID. Legacy packets carry a
16-bit index, the ID and 60 data bytes; high-speed bursts set bit 15 of the
header word to carry up to 4,080 data bytes (4,084 bytes on the wire, keeping
every full burst off exact 512-byte boundaries so DWC2 terminates DMA without
a zero-length packet) on 60-byte offsets. Only the final packet or a 60-byte
boundary split may be shorter. The driver processes bulk
completion before a simultaneous control request. Only valid sequential
packets advance the prefix. A USB reset drops the pending DMA transaction
and preserves completed packets. A kernel restart clears both IDs. CRC32
uses a 4-bit nibble lookup table to detect transmission errors without
providing authentication.

[Direct Arena streaming](../../kernel/arena_upload.blood) reuses EP2's 32 KiB
high-speed DMA buffer to write multi-megabyte assets directly into a resident
app's Arena at sustained high-speed rates (~4.5 MiB/s) without copying through
the 256 KiB RAM transfer banks. A 20-byte `BPDA` header packet (`0x41445042`,
target slot, arena byte offset, byte length and expected CRC32) arms a
streaming session that accepts raw 32 KiB bursts directly into the validated
physical Arena range while updating a running CRC32. Vendor IN `0x62` returns
the 48-byte `BPDA` session status (state, slot, offset, length, received,
running CRC32, expected CRC32, error code and session ID); vendor OUT `0x62`
with `wValue = 0x4250, wIndex = 1` aborts an active upload.

[Named file commands](../../kernel/disk_usb.blood) use a 64-byte EP2 packet
starting with 0x3144fff0, outside the upload packet range. Each command
includes a tag, directory version, operation, publication ID and CRC32,
then two 20-byte names. Only store consumes a verified publication.
Request 0x70 returns a `BPD1` directory slot and the last command result.
Request 0x71 reads one 64-byte chunk or a shorter tail. The host checks
the directory version and file CRC32 before writing the local copy.
These commands can only address RAM.

Vendor OUT 0x7a takes the published app ID in wValue and 0x4150 in
wIndex. Vendor IN 0x79 with wValue 0x4250 and zero index returns six
words. They hold `BPL1`, slot capacity, launch generation, ID, CRC32 and
first-frame result (0 bundled, 1 pending, 2 accepted, 3–12 failed).
The host matches generation, ID and CRC32 even if the launch ACK was lost.
Index 1 of the same request returns four words for the last runtime
stop. The count, app tag, Timer F sample and reason survive navigation
until restart. Reason 4 identifies a user trap and 13 identifies eight
preemptions. A normal Home action leaves the report alone.
Vendor IN 0x7b with wValue 0x4250 and index 0 or 1 returns two 24-byte RAM
slot records per page (four RAM install slots total on Home). Each contains
slot number, tag, grants and the padded label. Empty records contain just the
slot number. Vendor OUT 0x7c takes the low and high halves of the tag in
wValue and wIndex and removes it only from idle Home.

Vendor IN 0x7d with wValue 0x4250 and index 0 reads seven words without
starting the sensor. They give demand, phase, chip ID and saved control
byte in the low half, timestamp, packed axes, sample count and fault.
The fault high half identifies the failed phase.

The [Deck link](../../kernel/deck.blood) uses vendor IN requests with
16-byte replies. Four little-endian words carry `BPK3`, an event sequence,
a pending action and job status. The Linux [companion](../../companion/main.blood)
polls at 100 ms intervals and sends a sample about once a second.

| Request | wValue | wIndex |
| --- | --- | --- |
| 0x73 | 0x4250 | 1 opens a fresh session, 0 reads without consuming |
| 0x74 | CPU % in the low byte, RAM % in the high byte | Temperature in °C or 255 in the low byte, job status in the high byte |
| 0x75 | Sequence low half | Sequence high half |
| 0x76 | Two printable ASCII label bytes, low byte first | Pair number 0–11 |
| 0x76 | Optional live panel slot (1–3) | 12 |
| 0x77 | Used memory in MiB | Total MiB or zero if unavailable |
| 0x78 | Load % in the low byte, temperature in °C in the high byte | Power in watts or 65535 |

Actions 1–3 select slots in a host-local profile. The host sends four
pairs per label, padded with spaces, before the first sample. Unsent
slots stay disabled. Executable paths and arguments stay on the host.

A live panel tap sets bit 8 of the status word instead of queuing an
action. While that bit is set the companion stages memory with 0x77 and
publishes the full reading with 0x78. A temperature of 255 means unknown.
Load 255 clears the panel history and reports unavailable data. Leaving
the panel clears the request bit and any staged memory. The iPod ignores
late readings on other screens.

The low status byte is zero when idle. Otherwise it carries the action
in bits 0–1 and running, passed or failed (1–3) in
bits 2–3. The companion must claim the exact sequence with 0x75 before
launching a child. Claiming consumes the event, so a lost response can
drop a tap but cannot run it twice. A USB reset, new session or three
seconds without a sample discards pending work. The launcher opens usbfs
and drops privileges. The [Linux ioctl shim](../../companion/usb.c) keeps
that descriptor out of child processes.

Request 0x6a selects a published ID in wValue. A wIndex of 0x534c starts a
muted check. A wIndex of 0x5441 offers the clip on Home until the next
publication attempt. Only a physical tap starts audible output. Request
0x6b returns eight words for phase, result, ID, speaker selection, codec ID,
frame count, DMA microseconds and error detail.

Request 0x58 queues the fixed user test with no payload. A concurrent start
stalls. Request 0x59 returns seven words after the log ring containing the
result, preemptions, iteration count, exception, PC, fault address and fault
status. The host supplies no code, address or register values.

[USB input](../../kernel/remote.blood) uses one pending sample and one held
sample. Requests 0x5a and 0x5b start and move a contact with x and y in
wValue and wIndex. Request 0x5c presses one button by mask. Requests 0x5d
and 0x5e release and cancel. The foreground consumes each sample after
physical debounce and before dispatch. It handles one SETUP per turn,
so the next request sees the result. Request 0x5f returns three words
for the held sample, result and visible screen. Bit 10 marks the power
menu and bit 11 additionally marks restart confirmation.

Local input, bus reset and reconfiguration cancel the gesture. A lost
host times out after two seconds, or three for a Power hold.
The host cannot confirm a watchdog reset via input. That operation uses
the acknowledged restart request. USB samples leave the GPIO readings, touch report counters and driver log untouched.

[The log](../../kernel/diagnostics.blood) stores 64 fixed-size records in BSS.
The host reads by sequence number. Reads never consume an entry. The device
stalls requests outside the retained window so an overwritten slot cannot
silently masquerade as the requested event.

The [screenshot encoder](../../kernel/screenshot.blood) runs between draws.
Request 0x55 returns a 16-byte `BPS1` header with dimensions, capture ID and
run count. Each XRGB word uses the high byte for the number of additional
identical pixels. The linker reserves one word per pixel for the worst case.
Request 0x56 takes the capture ID in wValue and a packet number in wIndex.
Only the current capture is readable, up to 16 words at a time through the
existing transmit buffer. A reset or configuration change invalidates it.

## What the boot tests cover

`make smoke` loads the extracted kernel directly. `make uboot-smoke` starts the
[upstream loader](https://github.com/n72-linux/u-boot/tree/1af1ab2e64d7fbe9c68362b38b3ee3d6ac0c6084)
at 0x0b000000. [GDB](../../tests/n72.gdb) supplies synthetic timer, GPIO and
panel responses in flat RAM. U-Boot programs the display window, processes the
FIT and enters BloodPod. Both paths run the [kernel checks](../../tests/boot.gdb).
The tests observe the watchdog write in RAM. The direct boot also injects
a stalled SPI transfer and a synthetic touch through the FIFO registers.
It checks the resulting error and contact frames. [Simulated PMU replies](../../tests/battery.gdb)
check ADC control, the System reading, dimming, sleep and touch wakeup. [Synthetic USB events](../../tests/usb.gdb)
check the endpoint buffers, [interrupted transfers](../../tests/transfer.gdb),
log access, [page reuse after a simulated scanline wrap](../../tests/display.gdb)
and restart acknowledgement.
[QTest](../../tests/irq.gdb) drives the CPU IRQ pin to check vector entry,
stack use, return from idle and fallback on a stuck level.
The [user test](../../tests/user.gdb) interrupts the running loop, checks
resumption and compares the recovered Home frame. The [dashboard test](../../tests/dashboard.gdb)
preempts a real update, checks a submitted chart pixel and forces a
protected read on the next update. It then loads a faulting image, checks
rollback and exercises all five replacements over simulated EP0. It also
installs, reopens and removes Ink.
It checks that a System tap changes brightness once and that a Console
request fails without changing brightness. It checks a rendered CPU bar
from the history available at launch. It opens Flux through Home, switches
from Blood to Twist and verifies a reload clears the app page. The timer and VIC registers remain
synthetic. QEMU cannot confirm USB enumeration on a real bus, panel scanout,
button timing or a physical reset.

[ARM1176 fault tests](../../tests/pages.gdb) exercise read-only mappings,
unprivileged loads, unmapped addresses and pushes into all three guards.
[QEMU 10.2.1](https://github.com/qemu/qemu/blob/v10.2.1/target/arm/ptw.c#L1503-L1528)
ignores execute-never on ARMv6. A second [fetch test](../../tests/fetch.gdb)
boots the same image on a Cortex-A8 model to check prefetch aborts.

The standard build boots a valid staged FIT immediately. Otherwise it offers
[one USB DFU target](../../tests/dfu.gdb) covering 16 MiB of RAM at 0x09000000.
The [recovery build](../../arch/arm/n72ap/recovery.config) clears that window
before every download. This prevents a hung kernel from booting again from
stale RAM and keeps a partial download from reusing old bytes. U-Boot checks
the incoming image with `iminfo` before `bootm` and retries on failure.

Both builds require a way to enter U-Boot after reset. Its USB service ends
when it hands off to BloodPod. The [upstream installation guide](https://github.com/n72-linux/n72-linux/blob/main/docs/guide/installation.md)
covers persistent dual boot on MC units. A RAM-only entry path on early MB units
remains unconfirmed.
