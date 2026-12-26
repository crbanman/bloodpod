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

status=0
output=$(dfu-util -d "$device" -p "${BASH_REMATCH[1]}" -a payload -D "${1:-build/bloodpod.itb}" -R 2>&1) || status=$?
printf '%s\n' "$output"
if (( status == 251 )) && [[ $output == *"100%"*"Done!"*"Resetting USB"* ]]; then
    echo "Transfer completed. USB reset returned 251. Check the console before retrying." >&2
elif (( status != 0 )); then
    exit "$status"
else
    echo "Transfer completed. Check the iPod for the BloodPod console."
fi
