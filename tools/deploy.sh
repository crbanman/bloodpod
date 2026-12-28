#!/usr/bin/env bash
set -euo pipefail
export LC_ALL=C

# Fail closed before sending anything. Bind the transfer to the checked USB port
# and alternate name so another device cannot be selected by enumeration order.
device=05ac:ff00
listing=$(dfu-util --list --device "$device")
mapfile -t targets < <(grep '^Found ' <<< "$listing")
target='^Found DFU: \[05ac:ff00\] .*path="([0-9.-]+)", alt=0, name="payload"(,|$)'
if (( ${#targets[@]} != 1 )) || ! [[ ${targets[0]} =~ $target ]]; then
    echo "Expected exactly one N72 U-Boot DFU target ($device, alt 0, payload). Check the picker and USB connection." >&2
    exit 1
fi

path=${BASH_REMATCH[1]}
# Download without -R, then issue DFU_DETACH (-e) without a USB bus reset.
# U-Boot treats a post-detach USB reset as a reboot request (do_reset), which
# races with exiting dfu into bootm and can reboot back into the picker.
dfu-util -d "$device" -p "$path" -a payload -D "${1:-build/bloodpod.itb}"
dfu-util -d "$device" -p "$path" -e
echo "Transfer completed. Check the iPod for the BloodPod console."
