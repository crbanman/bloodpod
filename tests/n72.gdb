set $timer = 0x3c7000b4
# Advance Timer F on reads so U-Boot delays terminate. Timing is synthetic.
rwatch *(unsigned int*)$timer
set $timer_watch = $bpnum
commands
    silent
    set {unsigned int}$timer = *(unsigned int*)$timer + 100000
    continue
end

# GPIO ready. Model the DSI lane status transitions requested by the driver.
set {unsigned int}0x3970007c = 1
set $dsim = 0x3d800000
set $ready = 0x100503
set {unsigned int}$dsim = $ready
watch *(unsigned int*)($dsim + 0x14)
commands
    silent
    if (*(unsigned int*)($dsim + 0x14) & 0xf) == 0xa
        set {unsigned int}$dsim = 0x100230
    else
        set {unsigned int}$dsim = $ready
    end
    continue
end

# Answer the panel ID request with a synthetic four-byte DSI response.
watch *(unsigned int*)($dsim + 0x34)
commands
    silent
    if (*(unsigned int*)($dsim + 0x34) & 0xff) == 0x14
        set {unsigned int}($dsim + 0x44) = 0x400000
        set {unsigned int}($dsim + 0x2c) = 0x40000
        set {unsigned int}($dsim + 0x3c) = 0x41a
    end
    continue
end
