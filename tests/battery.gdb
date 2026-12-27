# The first attempt must leave I2C alone if the loader didn't configure it.
set $bat = (unsigned int*)&battery_state
set $light = (unsigned int*)&backlight_state
set $gap = 2000000
set $iic = 0x3c600000
if ($bat[0] & 255) != 2 || $bat[5] != 0 || *(unsigned int*)($iic + 12) != 0
    echo Missing I2C controller did not fail closed\n
    quit 1
end

# Simulate the loader's clock gates and enabled bus-hold event. Supply completion
# events and data from the PMU at the actual ARM register reads.
set {unsigned int}0x3c50006c = *(unsigned int*)0x3c50006c & ~0x800
set {unsigned int}0x3c50004c = *(unsigned int*)0x3c50004c & ~0x10
set {unsigned int}$iic = 0x3f51
hbreak *n72_read32 if $r0 == $iic + 0x20 || $r0 == $iic + 12
set $pmu_read = $bpnum
hbreak *n72_write32 if $r0 == $iic + 12
set $pmu_write = $bpnum
define pmu_reply
    set $sent = 0
    set $bat[6] = *(unsigned int*)$timer - $gap
    set $light[5] = $bat[6]
    continue
    while $pc == (unsigned int)&n72_read32 || $pc == (unsigned int)&n72_write32
        if $pc == (unsigned int)&n72_write32
            set $sent = ($sent << 8) | $r1
        else
            if $r0 == $iic + 0x20
                set {unsigned int}$r0 = 0x2300
            else
                set {unsigned int}$r0 = $arg0
            end
        end
        continue
    end
    if $pc != (unsigned int)&poll_timer || $sent != $arg1 || *(unsigned int*)($iic + 4) != 0x90 || *(unsigned int*)$iic != 0x3f51
        printf "Unexpected PMU transaction %x or missing STOP at %x\n", $sent, $pc
        quit 1
    end
end
# Battery power, 3964 mV with backlight on. Only the estimate uses 4000 mV.
pmu_reply 0 0xe604e7
pmu_reply 0 0xe605e7
pmu_reply 0 0xe602e7
pmu_reply 0 0xe64014
pmu_reply 32 0xe602e7
pmu_reply 2 0xe641e7
pmu_reply 187 0xe642e7
pmu_reply 0 0xe64000
pmu_reply 5 0xe631e7
if $bat[0] != 1 || $bat[1] != 0 || $bat[2] != 3964 || $bat[3] != 74 || $bat[5] != 0
    echo Battery compensation changed raw voltage or missed backlight state\n
    quit 1
end
# USB power returns. The PMU needs no additional backlight read.
pmu_reply 8 0xe604e7
pmu_reply 2 0xe605e7
pmu_reply 0 0xe602e7
pmu_reply 0 0xe64014
pmu_reply 32 0xe602e7
pmu_reply 0 0xe641e7
pmu_reply 192 0xe642e7
pmu_reply 0 0xe64000
# In between samples, read the boot level and verify each write.
set $gap = 1000
set $light[7] = *(unsigned int*)$timer - 2000000
pmu_reply 96 0xe630e7
if $light[0] != 96 || $light[1] != 96 || $light[3] != 0
    echo Backlight initialization failed\n
    quit 1
end
set $light[4] = *(unsigned int*)$timer - 30000000
continue
pmu_reply 0 0xe63018
pmu_reply 24 0xe630e7
if $light[0] != 96 || $light[1] != 24 || $light[2] != 1 || $light[3] != 0
    echo Idle dimming lost the preferred level\n
    quit 1
end
# Model the live N72 DSI link and the two controller enable bits.
set $dsim = 0x3d800000
set $scan = $clcd + 0x1b10
set $disp = (unsigned int*)&display_state
set {unsigned int}0x3c50004c = *(unsigned int*)0x3c50004c & ~0x80000
set {unsigned int}$dsim = 0x1004c3
set {unsigned int}($dsim+8) = 0x9b380002
set {unsigned int}($dsim+0x44) = 0x104001f
set {unsigned int}($dsim+0x10) = 0x7807027
set {unsigned int}($dsim+0x1c) = 0xd0060006
set {unsigned int}($dsim+0x4c) = 0x02000000
set {unsigned int}($clcd+0x1b24) = 0x13f01df
set {unsigned int}($clcd+0x400) = 1
set {unsigned int}($clcd+0x410) = 0x5aa55
set $window = *(unsigned int*)($clcd+0x24)
set {unsigned int}($dsim+0x18) = 0x81e00140
set {unsigned int}$clcd = 0x20085
# Sleep reads the inherited control, writes off and verifies the result.
set $light[4] = *(unsigned int*)$timer - 60000000
continue
pmu_reply 5 0xe631e7
pmu_reply 0 0xe63100
pmu_reply 0 0xe631e7
if $light[8] != 0x200 || $light[2] != 2 || $light[3] != 0
    echo Unexpected backlight sleep state\n
    quit 1
end
# Age the panel deadline without advancing unrelated PMU and touch timers.
define panel_age
    set $disp[13] = *(unsigned int*)$timer - $arg0
end
if $disp[12] != 1 || *(unsigned int*)($dsim+0x18) != 0x1e00140 || *(unsigned int*)($dsim+0x34) != 0x2805
    echo Missing panel display-off after verified backlight shutdown\n
    quit 1
end
set $paints = $disp[0]
panel_age 1
check_frame
if *(unsigned int*)($dsim+0x34) != 0x1005
    echo Missing panel sleep-in command\n
    quit 1
end
panel_age 120000
check_frame
set {unsigned int}$dsim = 0x1001c3
panel_age 1
check_frame
if *(unsigned int*)$scan != 0 || *(unsigned int*)($dsim+8) != 0x1b380002
    echo Video scan or DSI clock still requested\n
    quit 1
end
set {unsigned int}$scan = 2
panel_age 20000
check_frame
panel_age 1
check_frame
if *(unsigned int*)$clcd != 0x20084 || $disp[12] != 6 || $disp[15] != 1 || $disp[0] != $paints
    echo Controller did not reach retained sleep\n
    quit 1
end
# The backlight stays off through controller reset, lane synchronization
# and a fresh video stream. Model volatile registers lost during reset.
if *(unsigned int*)0x3cf001e0 != 0x1070e
    echo Panel reset not asserted while asleep\n
    quit 1
end
set {unsigned int}($s + 4) = 0x811801b8
check_frame
if *(unsigned int*)$clcd != 0x20184
    echo Missing display controller reset on wake\n
    quit 1
end
set {unsigned int}($clcd+0x24) = 0
set {unsigned int}($clcd+0x1b24) = 0
set {unsigned int}($clcd+0x400) = 0
panel_age 1000
check_frame
if *(unsigned int*)($dsim+4) != 1 || *(unsigned int*)($dsim+0x4c) != 0x2000000
    echo Missing DSI reset or bypass clock\n
    quit 1
end
set {unsigned int}($dsim+0x10) = 0
set {unsigned int}($dsim+0x1c) = 0
set {unsigned int}($dsim+0x44) = 0
panel_age 1
check_frame
if *(unsigned int*)($clcd+0x24) != $window || *(unsigned int*)($clcd+0x1b24) != 0x13f01df || *(unsigned int*)($clcd+0x400) != 1 || *(unsigned int*)($clcd+0x40c) != 0x5aa55
    echo Lost framebuffer, geometry or gamma during controller reset\n
    quit 1
end
if *(unsigned int*)($dsim+0x10) != 0x7807027 || *(unsigned int*)($dsim+0x1c) != 0xd0060006 || *(unsigned int*)($dsim+0x44) != 0x1f
    echo Missing link configuration after reset\n
    quit 1
end
pmu_reply 0 0xe63060
pmu_reply 96 0xe630e7
set $light[5] = *(unsigned int*)$timer - 1000
define link_step
    if *(unsigned int*)($dsim+0x14) != $arg0
        echo Incorrect DSI lane command\n
        quit 1
    end
    set {unsigned int}$dsim = $arg1
    panel_age 1000
    check_frame
end
link_step 0x100080 0x100103
link_step 0x80 0x100103
# Clock and one data lane have entered ULPS. Wait for the other lane.
link_step 0x8a 0x100210
link_step 0x8a 0x100230
link_step 0x8f 0x100103
link_step 0x8a 0x100103
link_step 0x80 0x100103
if *(unsigned int*)0x3cf001e0 != 0x1070f || (*(unsigned int*)$scan & 1) != 0
    echo Missing panel release before scanout\n
    quit 1
end
panel_age 6000
check_frame
if *(unsigned int*)($dsim+0x34) != 5 || *(unsigned int*)($dsim+8) != 0x1b380002
    echo Missing low-power NOP before high-speed clock startup\n
    quit 1
end
panel_age 10
check_frame
set {unsigned int}$dsim = 0x1004c3
panel_age 25000
expect_view 0x200
if *(unsigned int*)($dsim+8) != 0x9b380002 || *(unsigned int*)($dsim+0x18) != 0x81e00140 || (*(unsigned int*)$scan & 1) == 0
    echo Missing video restore before backlight enable\n
    quit 1
end
set {unsigned int}$scan = 1
panel_age 100
check_frame
if *(unsigned int*)($dsim+0x34) != 0x1105
    echo Wake skipped sleep-out\n
    quit 1
end
panel_age 134000
check_frame
if *(unsigned int*)($dsim+0x34) != 0x2905 || $light[8] != 0x200
    echo Incorrect display-on or early backlight enable\n
    quit 1
end
panel_age 101000
check_frame
pmu_reply 0 0xe63105
pmu_reply 5 0xe631e7
if $r7 != 0x200 || $light[8] != 0x205 || $light[0] != 96 || $light[1] != 96 || $light[2] != 0 || $light[3] != 0
    echo Touch did not restore the backlight\n
    quit 1
end
lift
disable $pmu_read
disable $pmu_write
if $bat[0] != 1 || $bat[1] != 3 || $bat[2] != 4000 || $bat[3] != 74 || $bat[5] != 0
    echo Incorrect battery voltage or charging state\n
    quit 1
end
set {unsigned int}$iic = 0
