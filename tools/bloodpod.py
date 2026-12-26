#!/usr/bin/env python3
"""Read BloodPod's private USB diagnostics or explicitly request a restart."""
import argparse
import ctypes
import errno
import fcntl
from pathlib import Path
import struct
import sys
import time


def device():
    # pid.codes 1209:0001 is shared by private test devices. Require the
    # product string as well, then verify the protocol on the opened handle.
    matches = []
    for path in Path("/sys/bus/usb/devices").glob("*"):
        def field(name):
            return (path / name).read_text().strip()
        try:
            if (field("idVendor"), field("idProduct")) != ("1209", "0001"):
                continue
            if field("product") == "BloodPod":
                matches.append(Path(f"/dev/bus/usb/{int(field('busnum')):03}/{int(field('devnum')):03}"))
        except FileNotFoundError:
            continue
    if len(matches) != 1:
        sys.exit(f"Expected one BloodPod USB device, found {len(matches)}")
    return matches[0]


def control(fd, request, value, index, size):
    # Linux USBDEVFS_CONTROL, native pointer size and alignment.
    buf = ctypes.create_string_buffer(size)
    setup = struct.pack("@BBHHHIP", 0xc0 if size else 0x40, request, value, index,
                        size, 1000, ctypes.addressof(buf) if size else 0)
    count = fcntl.ioctl(fd, 0xc0005500 | (len(setup) << 16), bytearray(setup))
    if count != size:
        sys.exit(f"Short USB response ({count}/{size})")
    return buf.raw


def status(fd):
    magic, version, *fields = struct.unpack("<4s7I", control(fd, 0x51, 0x4250, 0, 32))
    if magic != b"BPOD" or version != 1 or fields[2] > 64:
        sys.exit("Unexpected BloodPod diagnostic protocol")
    return fields


def event(data, expected):
    seq, now, flags, detail, cmd, retries, gap, duration, raw = struct.unpack("<8I16s", data)
    if seq != expected:
        sys.exit("Unexpected event sequence")
    kind = flags & 255
    label = {1: "touch boot", 2: "bad reply", 3: "recovered", 4: "first frame",
             5: "boot failed", 6: "SPI timeout"}.get(kind, "unknown")
    prefix = f"{seq:>6} {now:>10}us {label}"
    if kind in (1, 5, 6):
        return f"{prefix} {detail:08X}"
    ready = 'low' if flags & 256 == 0 else 'high'
    after = 'low' if flags & 512 == 0 else 'high'
    return (f"{prefix} detail={detail:08X} cmd={cmd & 255:02X}/{cmd >> 8} "
            f"retries={retries} irq={ready}->{after} gap={gap}us "
            f"elapsed={duration}us len_reply={raw.hex(' ')}")


def stream(fd, follow):
    last = None
    while True:
        now, head, kept, failures, frames, fault = status(fd)
        if last is None:
            print(f"BloodPod v1 timer={now}us frames={frames} errors={failures} "
                  f"last={fault:08X} retained={kept}", flush=True)
            last = (head - kept) & 0xffffffff
        pending = (head - last) & 0xffffffff
        if pending > kept:
            print(f"Lost {pending - kept} overwritten events", flush=True)
            last = (head - kept) & 0xffffffff
        # Start with the newest entry so a busy producer cannot keep
        # overwriting the oldest record before we even read one.
        events = []
        seq = head
        while seq != last:
            try:
                data = control(fd, 0x52, seq & 0xffff, seq >> 16, 48)
            except OSError as exc:
                if exc.errno != errno.EPIPE:
                    raise
                newest = status(fd)[1]
                if (newest - seq) & 0xffffffff < 64:
                    raise
                print(f"Lost {(seq - last) & 0xffffffff} events during read", flush=True)
                break
            events.append(event(data, seq))
            seq = (seq - 1) & 0xffffffff
        for line in reversed(events):
            print(line, flush=True)
        last = head
        if not follow:
            return
        time.sleep(0.02 if events else 0.1)


def main():
    args = argparse.ArgumentParser(description=__doc__)
    args.add_argument("command", choices=("log", "follow", "timer", "restart"))
    command = args.parse_args().command
    with device().open("r+b", buffering=0) as handle:
        if command == "timer":
            status(handle)
            now, mode, ticks, waits, latch = struct.unpack("<5I", control(handle, 0x54, 0x4250, 0, 20))
            names = ("probing", "idle", "timeout", "missed", "unexpected", "stuck")
            label = names[mode] if mode < len(names) else f"unknown({mode})"
            print(f"timer={now}us mode={label} irqs={ticks} waits={waits} latch={latch:08X}")
        elif command == "restart":
            status(handle)
            control(handle, 0x53, 0x4250, 0x7253, 0)
            print("BloodPod acknowledged restart")
        else:
            stream(handle, command == "follow")


if __name__ == "__main__":
    try:
        main()
    except KeyboardInterrupt:
        pass
    except OSError as error:
        sys.exit(f"USB diagnostics failed: {error}")
