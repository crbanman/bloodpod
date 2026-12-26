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
# A tap on Restart restores brightness before enable and must not arm it.
set {unsigned int}($s + 4) = 0x80a00180
continue
pmu_reply 0 0xe63060
pmu_reply 96 0xe630e7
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
