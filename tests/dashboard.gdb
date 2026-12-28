# Exercise the actual app entry, user stack and exception return with a
# synthetic live panel. The companion and physical USB are not involved.
set $deck = (unsigned int*)&deck_state
set $shell = (unsigned int*)&event_state
set $shell[5] = 0x20000000
set $deck[0] = 1
set $deck[1] = *(unsigned int*)$timer
set $deck[2] = 1
set $deck[7] = 1
set $deck[57] = 0x20555047
set $deck[63] = 2
set $deck[64] = 1
set $deck[67] = 0x28000100
set $deck[68] = 0x00f23259
set $deck[69] = 1
thbreak *app_main
continue
if $pc != (unsigned int)&app_main || ($cpsr & 0xff) != 0x50 || $r0 != (unsigned int)&user_data || $r1 != 16384
    echo Dashboard did not receive a private workspace in interruptible user mode\n
    quit 1
end
fire_tick 0
expect_view 0x20000000
if $deck[71] != 2 || $deck[80] != 0
    echo Preempted dashboard published unfinished output\n
    quit 1
end
# A compare latched during painting or SPI belongs to the kernel. It
# must be serviced before resuming the interrupted call.
fire_tick 0
if *(unsigned int*)&user_active != 0
    echo A pending kernel tick consumed an app slice before it could resume\n
    quit 1
end
expect_view 0x20000000
if $deck[71] != 1 || $deck[80] < 48 || $deck[72] != 0 || *(unsigned int*)($fb + 4*(263*320+298)) != 0x67dab5
    x/20xw $deck+63
    echo Dashboard did not resume and submit its graph\n
    quit 1
end
# Redirect only the guest's next call to the protected read. A real
# permission fault must discard the display list and leave Deck usable.
set $deck[69] = 1
thbreak *app_main
continue
if $pc != (unsigned int)&app_main
    echo Dashboard did not accept a second event\n
    quit 1
end
set $r1 = (unsigned int)&boot_status
set $pc = (unsigned int)&user_probe
expect_view 0x20000000
if $deck[63] != 0 || $deck[72] != 7 || $deck[80] != 0 || *(unsigned int*)&panic_record != 0
    echo Dashboard fault escaped the user boundary\n
    quit 1
end
# Publish a different first instruction through the production EP0
# handler. Its undefined instruction must fault and restore the old map.
python
import zlib, struct
image = open("dashboard.app", "rb").read()
def publish_app(data):
    ram = gdb.selected_inferior()
    ram.write_memory(int(gdb.parse_and_eval("(unsigned int)&transfer_banks")), data)
    ram.write_memory(int(gdb.parse_and_eval("(unsigned int)&transfer_state")),
                     struct.pack("<4I", 0, 1, len(data), zlib.crc32(data)))
def tagged(name, tag):
    data = open(name + ".app", "rb").read() + tag
    return data[:12] + struct.pack("<I", len(data)) + data[16:]
def check_image(data):
    active = gdb.parse_and_eval("(unsigned int*)&active_space")
    code_phys = int(active[6])
    code_words = int(active[7])
    ram = gdb.selected_inferior()
    assert bytes(ram.read_memory(code_phys, len(data))) == data
    padded = ((len(data) + 4095) // 4096) * 4096
    assert code_words * 4 == padded
    assert bytes(ram.read_memory(code_phys + padded - 4, 4)) == data.ljust(padded, b"\0")[-4:]
end
define start_app
    set {unsigned int}$state = 1
    set {unsigned int}&diagnostics = 1
    set {unsigned int}$rx = 0x00017a40
    set {unsigned int}($rx + 4) = 0x4150
    set {unsigned int}($usbbase + 0x14) = 0x80000
    set {unsigned int}($usbbase + 0xb08) = 8
    thbreak *app_main
    continue
    if $pc != (unsigned int)&app_main || $deck[76] != 1 || ($cpsr & 31) != 16
        echo Expected a fresh user call for the new app\n
        quit 1
    end
    set $active_data = ((unsigned int*)&active_space)[2]
    if ((unsigned int*)$active_data)[60] != 0 || ((unsigned int*)$active_data)[16383] != 0 || $sp != (unsigned int)&user_stack_top
        echo Leaked workspace or stack across app launch\n
        quit 1
    end
    if $r1 != ((unsigned int*)&transfer_banks)[5]
        echo Wrong workspace length for app ABI\n
        quit 1
    end
    ack
    if $argc == 2
        # Simulate a Console image writing an unauthorized backlight request.
        set ((unsigned int*)$active_data)[63] = $arg1
    end
    expect_view $arg0
end
python publish_app(image[:32] + bytes.fromhex("f000f0e7") + image[36:])
start_app 0x20000000
if $deck[76] != 4 || $deck[80] != 0 || *(unsigned int*)&panic_record != 0
    x/18xw $deck+63
    echo Failed trial escaped user mode or published output\n
    quit 1
end
# A failed trial must free TRIAL_SLOT cleanly.
if ((unsigned int*)&space_table)[4 + 9 * 12] != 0
    echo Failed trial leaked TRIAL_SLOT\n
    quit 1
end
# A full window carries a sentinel at the end of its last code page.
python dashboard = tagged("dashboard", bytes(262144 - len(image) - 4) + b"gpu!")
python publish_app(dashboard)
start_app 0x20000000
if $deck[73] != 2 || $deck[76] != 2 || $deck[80] == 0
    echo App replacement did not publish its first frame\n
    quit 1
end
python check_image(dashboard)
# The replacements must survive switching away in their own resident spaces.
# The Console only uses the original 320-word prefix. Check ABI 1 entry.
python console = bytearray(tagged("console", b"dbg!"))
python struct.pack_into("<I", console, 4, 1)
python struct.pack_into("<I", console, 20, 320)
python console = bytes(console)
python publish_app(console)
start_app 0x100
python check_image(console)
set {unsigned int}$state = 0xffffffff
set $shell[5] = 0x20000000
set $deck[63] = 2
set $deck[69] = 1
expect_view 0x20000000
python check_image(dashboard)
set $shell[5] = 0x100
expect_view 0x100
python check_image(console)
set $light = (unsigned int*)&backlight_state
set $light[0] = 96
set $light[1] = 96
set $light[3] = 0
# Keep the PMU in its STOP interval. This test checks the requested
# level. battery.gdb separately drives the hardware transactions.
set $light[5] = *(unsigned int*)$timer
python system_app = tagged("system", b"sys!")
python publish_app(system_app)
start_app 0x200
python check_image(system_app)
# Complete one brightness tap with the real app and return SVC.
set {unsigned int}$rx = 0x01185a40
set {unsigned int}($rx + 4) = 440
set {unsigned int}($usbbase + 0x14) = 0x80000
set {unsigned int}($usbbase + 0xb08) = 8
expect_view 0x8200
ack
set {unsigned int}$rx = 0x42505d40
set {unsigned int}($rx + 4) = 0
set {unsigned int}($usbbase + 0x14) = 0x80000
set {unsigned int}($usbbase + 0xb08) = 8
expect_view 0x200
ack
expect_view 0x200
if $light[0] != 120
    echo System did not adjust brightness exactly once\n
    quit 1
end
python publish_app(console)
start_app 0 2
if $deck[76] != 12 || $light[0] != 120 || $deck[80] != 0
    echo Unauthorized Console request changed the backlight or published output\n
    quit 1
end
# A fourth replacement uses the same user entry and switch path. CPU
# history is visible immediately, without a GPU sample or a Hold button.
set $deck[7] = 1
set $deck[55] = 0x002b324b
python stats_app = tagged("stats", b"cpu!")
python publish_app(stats_app)
start_app 0x20000000
if $deck[63] != 1 || $deck[76] != 2 || $deck[80] < 48 || *(unsigned int*)($fb + 4*(315*320+298)) != 0xff4258
    echo CPU Stats did not submit its chart through the common app entry\n
    quit 1
end
python check_image(stats_app)
set {unsigned int}$state = 0xffffffff
set $deck[0] = 0
set $shell[5] = 0

# Launch a regular grid app via its Home tile, switch layers, confirm
# resident state survives switching away to Console and back, and verify
# that replacing it over USB starts with a fresh space in the same slot.
define grid_input
    set {unsigned int}$rx = $arg0
    set {unsigned int}($rx + 4) = $arg1
    set {unsigned int}($usbbase + 0x14) = 0x80000
    set {unsigned int}($usbbase + 0xb08) = 8
    expect_view $arg2
    ack
end
set {unsigned int}$state = 1
grid_input 0x00ea5a40 202 0x04000000
grid_input 0x42505d40 0 0x50
if $deck[81] != 0x80c00001
    echo Flux did not start with the fluid layer\n
    quit 1
end
dump binary memory fluid.xrgb $fb $end
# Double tap reveals diagnostics, then use the bottom-right mode key.
grid_input 0x00805a40 220 0x01000050
grid_input 0x42505d40 0 0x50
grid_input 0x00805a40 220 0x01000050
grid_input 0x42505d40 0 0x50
grid_input 0x01085a40 450 0x01000050
grid_input 0x42505d40 0 0x50
set $flux_data = ((unsigned int*)&active_space)[2]
set $flux_asid = ((unsigned int*)&active_space)[1]
if ((unsigned int*)$flux_data)[330] != 1 || $deck[81] != 0x90e00000 || *(unsigned int*)$fb != 0x1b1b1b
    echo Flux did not switch layers and submit its vectors on release\n
    quit 1
end
dump binary memory flux.xrgb $fb $end
# Cross zero tilt on an upward drag. The original projection overflowed
# here, causing a user fault and an unexpected return to Home.
grid_input 0x00945a40 270 0x01000050
grid_input 0x00945b40 214 0x01000050
grid_input 0x42505d40 0 0x50
if ((unsigned int*)$flux_data)[325] != 1002
    echo Tilt did not wrap on an upward drag\n
    quit 1
end
# Switch away to Home -> Console -> Home -> Flux: resident ASID and Twist state persist.
grid_input 0x00085c40 0 0x58
grid_input 0x42505d40 0 0
grid_input 0x00ea5a40 290 0x06000000
grid_input 0x42505d40 0 0x100
if ((unsigned int*)&active_space)[1] == $flux_asid || ((unsigned int*)&active_space)[2] == $flux_data
    echo Console shared Flux ASID or workspace\n
    quit 1
end
grid_input 0x00085c40 0 0x108
grid_input 0x42505d40 0 0
grid_input 0x00ea5a40 202 0x04000000
grid_input 0x42505d40 0 0x50
if ((unsigned int*)&active_space)[1] != $flux_asid || ((unsigned int*)$flux_data)[330] != 1 || ((unsigned int*)$flux_data)[325] != 1002
    echo Resident Flux lost state or ASID across app switch\n
    quit 1
end
python flux = tagged("flux", b"flx!")
python publish_app(flux)
start_app 0x50
set $flux_data = ((unsigned int*)&active_space)[2]
if $deck[76] != 2 || ((unsigned int*)$flux_data)[330] != 0
    echo Grid app retained state across replacement\n
    quit 1
end
python check_image(flux)
set {unsigned int}$state = 0xffffffff
set $shell[5] = 0

# Ink is absent from the bundle. Its first good call returns to Home.
# Change mappings twice to prove the new tile reopens the accepted image.
python ink = open("ink.app", "rb").read()
python publish_app(ink)
start_app 0
if $deck[76] != 2 || $shell[15] != 1
    echo Standalone app did not publish a Home tile\n
    quit 1
end
grid_input 0x00ea5a40 202 0x04000000
grid_input 0x42505d40 0 0x50
grid_input 0x00085c40 0 0x58
grid_input 0x42505d40 0 0
grid_input 0x00565a40 374 0x07000000
grid_input 0x42505d40 0 0x60
python check_image(ink)
grid_input 0x01125a40 32 0x40000060
grid_input 0x42505d40 0 0
grid_input 0x4e497c40 0x314b 0
if $shell[15] != 0 || ((unsigned int*)&space_table)[4 + 5 * 12] != 0
    echo Removed app still has a Home tile or resident space\n
    quit 1
end

# Standalone 4 MiB Arena app: maps 4 MiB at 0x40000000, sweeps all 1024 pages
# in user mode with 0 errors, increments pass counter on tap, and frees all 4 MiB on removal.
set $pool_before_arena = ((unsigned int*)&phys_pool)[1]
python publish_app(open("arena.app", "rb").read())
start_app 0
if $deck[76] != 2 || $shell[15] != 1
    echo Arena app did not publish a Home tile\n
    quit 1
end
grid_input 0x00565a40 374 0x07000000
grid_input 0x42505d40 0 0x60
set $arena_data = ((unsigned int*)&active_space)[2]
if ((unsigned int*)&active_space)[4] != 0x40000000 || ((unsigned int*)&active_space)[5] != 4 * 1024 * 1024
    echo Arena app did not receive its 4 MiB mapping\n
    quit 1
end
if ((unsigned int*)$arena_data)[320] != 1 || ((unsigned int*)$arena_data)[321] != 1024 || ((unsigned int*)$arena_data)[322] != 0
    echo Arena 4 MiB sweep failed in user mode\n
    quit 1
end
grid_input 0x00805a40 220 0x01000060
grid_input 0x42505d40 0 0x60
if ((unsigned int*)$arena_data)[320] != 2 || ((unsigned int*)$arena_data)[322] != 0
    echo Arena resweep on tap failed\n
    quit 1
end
grid_input 0x00085c40 0 0x68
grid_input 0x42505d40 0 0
grid_input 0x52417c40 0x314e 0
if $shell[15] != 0 || ((unsigned int*)&phys_pool)[1] != $pool_before_arena
    echo Removing Arena app leaked physical pages\n
    quit 1
end

# Standalone VFP11 app: runs f32/f64 + sqrt + RunFast subnormal probe in user mode,
# then survives a timer IRQ preemption mid-VFP-loop with full d0-d15/FPSCR save/restore.
set $pool_before_fpu = ((unsigned int*)&phys_pool)[1]
python publish_app(open("fpu.app", "rb").read())
start_app 0
if $deck[76] != 2 || $shell[15] != 1
    echo FPU app did not publish a Home tile\n
    quit 1
end
grid_input 0x00565a40 374 0x07000000
grid_input 0x42505d40 0 0x60
set $fpu_data = ((unsigned int*)&active_space)[2]
if ((unsigned int*)$fpu_data)[320] != 1 || ((unsigned int*)$fpu_data)[321] != 1 || ((unsigned int*)$fpu_data)[325] != 0
    echo VFP11 pass 1 failed or did not flush subnormal under RunFast\n
    quit 1
end
set $fpu_p1_f32 = ((unsigned int*)$fpu_data)[322]
set $fpu_p1_f64_lo = ((unsigned int*)$fpu_data)[323]
set $fpu_p1_f64_hi = ((unsigned int*)$fpu_data)[324]
# Tap to re-run pass 1 while preempting mid-VFP-loop (reset PASSES after touch-down).
set {unsigned int}$rx = 0x00805a40
set {unsigned int}($rx + 4) = 220
set {unsigned int}($usbbase + 0x14) = 0x80000
set {unsigned int}($usbbase + 0xb08) = 8
expect_view 0x01000060
ack
set ((unsigned int*)$fpu_data)[320] = 0
set {unsigned int}$rx = 0x42505d40
set {unsigned int}($rx + 4) = 0
set {unsigned int}($usbbase + 0x14) = 0x80000
set {unsigned int}($usbbase + 0xb08) = 8
thbreak *app_main
continue
# Step into the live VFP11 loop so d0-d15 hold active intermediate values.
stepi 200
fire_tick 0
expect_view 0x60
ack
set $vfp_ctx = (unsigned int*)&user_vfp_context
if ($vfp_ctx[32] & 0x03000000) != 0x03000000 || ($vfp_ctx[0] == 0 && $vfp_ctx[2] == 0 && $vfp_ctx[4] == 0 && $vfp_ctx[16] == 0)
    echo VFP11 context save did not capture live registers or RunFast FPSCR\n
    quit 1
end
# Preempted call must resume and match the uninterrupted pass 1 bits exactly.
expect_view 0x60
if ((unsigned int*)$fpu_data)[320] != 1 || ((unsigned int*)$fpu_data)[321] != 1 || ((unsigned int*)$fpu_data)[322] != $fpu_p1_f32 || ((unsigned int*)$fpu_data)[323] != $fpu_p1_f64_lo || ((unsigned int*)$fpu_data)[324] != $fpu_p1_f64_hi || ((unsigned int*)$fpu_data)[325] != 0
    echo VFP11 state corrupted across timer IRQ preemption\n
    quit 1
end
grid_input 0x00085c40 0 0x68
grid_input 0x42505d40 0 0
grid_input 0x50467c40 0x3155 0
if $shell[15] != 0 || ((unsigned int*)&phys_pool)[1] != $pool_before_fpu
    echo Removing FPU app leaked physical pages\n
    quit 1
end

# Standalone VFP11 + PowerVR MBX Lite 3D app: verifies USE_GPU scene staging,
# explicit hardware-absent reporting in QEMU (never faking success), scene
# switching on tap, and complete page reclaim on removal.
set $pool_before_poly = ((unsigned int*)&phys_pool)[1]
python publish_app(open("poly.app", "rb").read())
start_app 0
if $deck[76] != 2 || $shell[15] != 1
    echo Poly 3D app did not publish a Home tile\n
    quit 1
end
grid_input 0x00565a40 374 0x07000000
grid_input 0x42505d40 0 0x60
set $poly_data = ((unsigned int*)&active_space)[2]
set $gpu_buf = (unsigned int*)&gpu_scene
if $gpu_buf[0] != 0x34445042 || $gpu_buf[2] < 200 || $gpu_buf[2] > 1024 || $gpu_buf[4] != 1
    echo Poly 3D v2 scene did not stage cleanly or faked MBX hardware in QEMU\n
    quit 1
end
# Tap switches TORUS (0) -> CRYSTAL (1) -> WAVE (2) -> TEX CUBE (3) with hardware texture.
grid_input 0x00a05a40 240 0x01000060
grid_input 0x42505d40 0 0x60
if ((unsigned int*)$poly_data)[321] != 1 || $gpu_buf[0] != 0x34445042 || $gpu_buf[2] < 20
    echo Poly 3D tap did not switch scene cleanly\n
    quit 1
end
grid_input 0x00a05a40 240 0x01000060
grid_input 0x42505d40 0 0x60
grid_input 0x00a05a40 240 0x01000060
grid_input 0x42505d40 0 0x60
if ((unsigned int*)$poly_data)[321] != 3 || $gpu_buf[9] < 4 || $gpu_buf[11] == 0
    echo Poly 3D textured cube scene did not stage quads and Arena texture\n
    quit 1
end
grid_input 0x00085c40 0 0x68
grid_input 0x42505d40 0 0
grid_input 0x4c507c40 0x3159 0
if $shell[15] != 0 || ((unsigned int*)&phys_pool)[1] != $pool_before_poly
    echo Removing Poly app leaked physical pages\n
    quit 1
end

# Standalone VFP11 + circular PL080 DMA Synth app: stays silent on open,
# synthesizes stereo PCM into audio_ring on pad touch, stops on Home, and
# frees all physical pages on removal.
set $pool_before_synth = ((unsigned int*)&phys_pool)[1]
python publish_app(open("synth.app", "rb").read())
start_app 0
if $deck[76] != 2 || $shell[15] != 1
    echo Synth app did not publish a Home tile\n
    quit 1
end
grid_input 0x00565a40 374 0x07000000
grid_input 0x42505d40 0 0x60
set $st = (unsigned int*)&audio_stream
set $ring = (unsigned int*)&audio_ring
if $st[1] != 0
    echo Synth started audio before any key was touched\n
    quit 1
end
# Touch pad C4 at (40, 310): synthesizes non-zero PCM into audio_ring and requests stream.
grid_input 0x00285a40 310 0x01000060
if $st[0] != 6 || $st[1] != 1 || ($ring[16] == 0 && $ring[32] == 0 && $ring[64] == 0)
    echo Synth did not synthesize PCM or arm circular audio stream\n
    quit 1
end
grid_input 0x42505d40 0 0x60
grid_input 0x00085c40 0 0x68
grid_input 0x42505d40 0 0
if $st[1] != 0
    echo Leaving Synth via Home did not stop circular audio stream\n
    quit 1
end
grid_input 0x59537c40 0x314e 0
if $shell[15] != 0 || ((unsigned int*)&audio_state)[0] != 0 || ((unsigned int*)&phys_pool)[1] != $pool_before_synth
    echo Removing Synth app leaked physical pages or left audio active\n
    quit 1
end

# Cross-ASID background audio multitasking: install both Poly (slot 6) and
# Synth (slot 7), enable Synth SEQ BG, leave Synth to open 3D MBX, and verify
# Synth synthesizes fresh PCM in its own ASID while 3D MBX runs in foreground.
set $pool_before_bg = ((unsigned int*)&phys_pool)[1]
python publish_app(open("poly.app", "rb").read())
start_app 0
python publish_app(open("synth.app", "rb").read())
start_app 0
if $shell[15] != 3
    echo Failed to install both Poly and Synth into separate Home slots\n
    quit 1
end
# Open Synth (slot 7 -> tile 8 at (234, 370)) and tap SEQ BG button at (260, 236).
grid_input 0x00ea5a40 370 0x08000000
grid_input 0x42505d40 0 0x70
grid_input 0x01045a40 236 0x01000070
grid_input 0x42505d40 0 0x70
if $st[0] != 7 || $st[1] != 1 || $st[11] != 1
    echo Synth SEQ BG did not arm background audio streaming\n
    quit 1
end
# Return Home and open 3D MBX (slot 6 -> tile 7 at (86, 370)); stream stays alive!
grid_input 0x00085c40 0 0x78
grid_input 0x42505d40 0 0
if $st[1] != 1 || $st[11] != 1
    echo Leaving Synth with SEQ BG dropped background audio stream\n
    quit 1
end
grid_input 0x00565a40 370 0x07000000
grid_input 0x42505d40 0 0x60
# Simulate active PL080 half-buffer flip while 3D MBX is visible in foreground.
set ((unsigned int*)&audio_state)[0] = 10
set $st[5] = 1
set $st[6] = 1
set $st[7] = 0
set $ring[256] = 0
set $ring[300] = 0
# Step one turn on 3D MBX -> kernel dispatches a background ASID slice to Synth!
grid_input 0x00a05a40 240 0x01000060
if $st[12] < 1 || $st[7] != 1 || ($ring[256] == 0 && $ring[280] == 0 && $ring[320] == 0)
    echo Background ASID audio slice did not refill audio_ring while 3D MBX ran\n
    quit 1
end
grid_input 0x42505d40 0 0x60
grid_input 0x00085c40 0 0x68
grid_input 0x42505d40 0 0
# Clean up background stream state and remove both apps, verifying zero page leaks.
set $st[1] = 0
set $st[11] = 0
set ((unsigned int*)&audio_state)[0] = 0
grid_input 0x59537c40 0x314e 0
grid_input 0x4c507c40 0x3159 0
if $shell[15] != 0 || ((unsigned int*)&phys_pool)[1] != $pool_before_bg
    echo Removing background-multitasking apps leaked physical pages\n
    quit 1
end

# Standalone VFP11 + USE_SURFACE Fractal app: verifies 160x240 -> 320x480
# Arena pixel surface blitting, tap-to-zoom, Julia mode toggle, and complete
# physical page reclaim on removal.
set $pool_before_fractal = ((unsigned int*)&phys_pool)[1]
python publish_app(open("fractal.app", "rb").read())
start_app 0
if $deck[76] != 2 || $shell[15] != 1
    echo Fractal app did not publish a Home tile\n
    quit 1
end
grid_input 0x00565a40 374 0x07000000
grid_input 0x42505d40 0 0x60
set $surf = (unsigned int*)&surface_state
set $frac_data = ((unsigned int*)&active_space)[2]
if $surf[0] != 6 || $surf[1] != 2 || *(unsigned int*)($fb + 120 * 320 * 4 + 40 * 4) == 0x000a0a0a
    echo Fractal Arena pixel surface did not blit to framebuffer\n
    quit 1
end
# Tap on fractal canvas (120, 240) to zoom in 2x, then tap MND/JUL button (40, 16).
grid_input 0x00785a40 240 0x01000060
grid_input 0x42505d40 0 0x60
if ((unsigned int*)$frac_data)[325] != 1
    echo Fractal canvas tap did not zoom in\n
    quit 1
end
grid_input 0x00285a40 16 0x01000060
grid_input 0x42505d40 0 0x60
if ((unsigned int*)$frac_data)[321] != 1
    echo Fractal HUD tap did not switch to Julia mode\n
    quit 1
end
grid_input 0x00085c40 0 0x68
grid_input 0x42505d40 0 0
grid_input 0x4e4d7c40 0x3144 0
if $shell[15] != 0 || ((unsigned int*)&phys_pool)[1] != $pool_before_fractal
    echo Removing Fractal app leaked physical pages\n
    quit 1
end

# The fullscreen app gets the former Home button, the far corner and
# every pixel in between. The physical Home key still exits.
python publish_app(open("touch.app", "rb").read())
start_app 0
grid_input 0x00565a40 374 0x07000000
grid_input 0x42505d40 0 0x60
grid_input 0x01125a40 32 0x01000060
set $touch_data = ((unsigned int*)&active_space)[2]
if ((unsigned int*)$touch_data)[7] != 0x81120020 || *(unsigned int*)($fb+32*320*4) != 0xff4258
    echo Fullscreen app did not get the Home hitbox or paint to the left edge\n
    quit 1
end
grid_input 0x013f5b40 479 0x01000060
if *(unsigned int*)($end-4) != 0xff4258
    echo Fullscreen crosshair did not reach the last pixel\n
    quit 1
end
grid_input 0x42505d40 0 0x60
grid_input 0x00085c40 0 0x68
grid_input 0x42505d40 0 0
grid_input 0x43547c40 0x3148 0
set {unsigned int}$state = 0xffffffff
