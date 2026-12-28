#!/usr/bin/env python3
"""Drive BloodPod inputs, transfer RAM data, run diagnostics or request a restart."""
import argparse
import ctypes
import errno
import fcntl
import json
import math
import os
import pwd
import re
from pathlib import Path
import struct
import subprocess
import sys
import time
from typing import NamedTuple
import zlib


def device(*, optional=False):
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
    if optional and not matches:
        return None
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


def bulk_out(fd, data):
    # USBDEVFS_BULK. One packet per request, even on a full-speed bus.
    buf = ctypes.create_string_buffer(data, len(data))
    request = struct.pack("@IIIP", 2, len(data), 1000, ctypes.addressof(buf))
    count = fcntl.ioctl(fd, 0xc0005502 | (len(request) << 16), bytearray(request))
    if count != len(data):
        sys.exit(f"Short USB write ({count}/{len(data)})")


def bulk_in(fd, size):
    buf = ctypes.create_string_buffer(size)
    request = struct.pack("@IIIP", 0x81, size, 1000, ctypes.addressof(buf))
    count = fcntl.ioctl(fd, 0xc0005502 | (len(request) << 16), bytearray(request))
    if count != size:
        sys.exit(f"Short USB read ({count}/{size})")
    return buf.raw


def status(fd):
    magic, version, *fields = struct.unpack("<4s7I", control(fd, 0x51, 0x4250, 0, 32))
    if magic != b"BPOD" or version != 1 or fields[2] > 64:
        sys.exit("Unexpected BloodPod diagnostic protocol")
    return fields


class Transfer(NamedTuple):
    capacity: int
    published: int
    length: int
    crc: int
    pending: int
    target: int
    expected: int
    received: int
    prefix: int


def transfer_info(fd):
    try:
        header = control(fd, 0x60, 0x4250, 0, 40)
    except OSError as exc:
        if exc.errno == errno.EPIPE:
            sys.exit("The running kernel does not support RAM transfers.")
        raise
    magic, *fields = struct.unpack("<4s9I", header)
    info = Transfer(*fields)
    if (magic != b"BPR1" or not 0 < info.capacity <= 65536 * 60
            or max(info.published, info.pending) > 0xffff or info.length > info.capacity
            or not info.received <= info.target <= info.capacity
            or (info.received != info.target and info.received % 60)
            or (info.pending and info.pending == info.published)):
        sys.exit("Invalid BloodPod RAM transfer report")
    return info


def matches_upload(info, data, crc):
    return (info.pending and info.target == len(data) and info.expected == crc
            and info.prefix == zlib.crc32(data[:info.received]))


def transfer_chunk(fd):
    try:
        (chunk,) = struct.unpack("<I", control(fd, 0x60, 0x4250, 1, 4))
    except OSError as exc:
        if exc.errno == errno.EPIPE:
            return 60
        raise
    return chunk if chunk in (60, 4080) else 60


def put(fd, info, data):
    if len(data) > info.capacity:
        sys.exit(f"Input exceeds the {info.capacity:,}-byte RAM buffer")
    # Claim interface zero for bulk I/O. Closing the device releases it.
    fcntl.ioctl(fd, 0x8004550f, bytearray(4))
    chunk = transfer_chunk(fd)
    crc = zlib.crc32(data)
    if not matches_upload(info, data, crc):
        bulk_out(fd, struct.pack("<III", 0x4250, len(data), crc))
        info = transfer_info(fd)
        if info.received or not matches_upload(info, data, crc):
            sys.exit("RAM upload did not start")
    offset = info.received
    while offset < len(data):
        size = min(chunk, len(data) - offset)
        # Keep every high-speed burst off exact 512-byte multiples so DWC2
        # terminates the 4 KiB DMA immediately without needing a ZLP.
        if chunk > 60 and (size + 4) % 512 == 0:
            size = ((size - 1) // 60) * 60 or 60
        seq = (offset // 60) | (0x8000 if chunk > 60 else 0)
        header = struct.pack("<HH", seq, info.pending)
        bulk_out(fd, header + data[offset:offset + size])
        offset += size
    control(fd, 0x63, info.pending, 0, 0)
    result = transfer_info(fd)
    if (result.published, result.length, result.crc) != (info.pending, len(data), crc):
        sys.exit("RAM upload did not commit")
    resumed = f" (resumed at {info.received:,})" if info.received else ""
    print(f"Uploaded {len(data):,} bytes  CRC32 {crc:08X}{resumed}")
    return result


class ArenaUpload(NamedTuple):
    state: int
    slot: int
    capacity: int
    target: int
    received: int
    crc: int
    done_gen: int


def arena_status_info(fd):
    try:
        raw = control(fd, 0x62, 0x4250, 0, 32)
    except OSError as exc:
        if exc.errno == errno.EPIPE:
            sys.exit("The running kernel does not support direct Arena uploads.")
        raise
    magic, *fields = struct.unpack("<4s7I", raw)
    if magic != b"BPU1":
        sys.exit("Invalid BloodPod Arena upload report")
    return ArenaUpload(*fields)


def arena_status(fd):
    status(fd)
    info = arena_status_info(fd)
    names = ("idle", "active", "ok", "crc_err", "aborted")
    label = names[info.state] if info.state < len(names) else f"unknown({info.state})"
    print(f"arena-upload state={label} slot={info.slot + 1} cap={info.capacity:,} "
          f"recv={info.received:,}/{info.target:,} crc={info.crc:08X} gen={info.done_gen}")


def arena_put_bytes(fd, data, *, slot=0, offset=0, quiet=False):
    if offset < 0 or offset % 4 != 0:
        sys.exit("Arena offset must be a non-negative multiple of 4")
    if len(data) == 0:
        sys.exit("Arena upload payload cannot be empty")
    if len(data) % 4 != 0:
        data = data + bytes(4 - (len(data) % 4))
    status(fd)
    fcntl.ioctl(fd, 0x8004550f, bytearray(4))
    control(fd, 0x62, 0x4250, 1, 0)
    chunk = 32768 if transfer_chunk(fd) > 60 else 64
    crc = zlib.crc32(data)
    t0 = time.monotonic()
    bulk_out(fd, struct.pack("<5I", 0x41445042, slot, offset, len(data), crc))
    info = arena_status_info(fd)
    if info.state != 1 or info.target != len(data) or info.received != 0:
        sys.exit(f"Arena upload refused (state={info.state}, cap={info.capacity:,}, need={offset + len(data):,})")
    pos = 0
    total = len(data)
    next_report = 1024 * 1024
    while pos < total:
        end = min(pos + chunk, total)
        bulk_out(fd, data[pos:end])
        pos = end
        if not quiet and total >= 2 * 1024 * 1024 and pos >= next_report:
            dt = max(time.monotonic() - t0, 1e-6)
            print(f"\r  {pos / 1048576:.1f}/{total / 1048576:.1f} MiB ({pos / 1048576 / dt:.2f} MiB/s)...",
                  end="", file=sys.stderr, flush=True)
            next_report += 1024 * 1024
    if not quiet and total >= 2 * 1024 * 1024:
        print("", file=sys.stderr)
    done = arena_status_info(fd)
    if done.state != 2 or done.received != total or done.crc != crc:
        sys.exit(f"Arena upload failed (state={done.state}, recv={done.received}/{total}, "
                 f"crc={done.crc:08X} != {crc:08X})")
    dt = max(time.monotonic() - t0, 1e-6)
    if not quiet:
        print(f"Uploaded {total:,} bytes to slot {done.slot + 1} arena+{offset} in {dt:.2f}s "
              f"({total / 1048576 / dt:.2f} MiB/s)  CRC32 {crc:08X}")
    return done


def arena_put_file(fd, path, *, slot=0, offset=0):
    data = Path(path).read_bytes()
    return arena_put_bytes(fd, data, slot=slot, offset=offset)


def llm_load_model(fd, path, *, slot=0):
    data = Path(path).read_bytes()
    if len(data) < 144 or data[:4] != b"BPLM":
        sys.exit(f"{path} is not a BPLM model")
    # Clear magic word first, stream body at +4, then publish magic word atomically.
    arena_put_bytes(fd, bytes(4), slot=slot, offset=0, quiet=True)
    arena_put_bytes(fd, data[4:], slot=slot, offset=4)
    arena_put_bytes(fd, data[:4], slot=slot, offset=0, quiet=True)
    print(f"Published BPLM model ({len(data):,} bytes) atomically into TINY LLM Arena")


def llm_send_prompt(fd, options):
    sys.path.insert(0, str(Path(__file__).resolve().parent))
    import export_llm
    info = arena_status_info(fd)
    cap = info.capacity
    if cap == 0:
        # Query resident spaces to find the active LLM Arena capacity.
        slot_cap = 0
        for page_idx, sz in ((2, 56), (3, 16)):
            raw = control(fd, 0x79, 0x4250, page_idx, sz)
            for i in range(0, sz, 8):
                w0, w1 = struct.unpack_from("<2I", raw, i)
                mib = w1 >> 16
                if (w0 >> 31) and mib >= 16:
                    slot_cap = mib * 1024 * 1024
        cap = slot_cap
    if cap < 4096:
        sys.exit("No active LLM Arena found (open TINY LLM on the iPod first)")
    seq = int(time.time() * 1000) & 0x7fffffff or 1
    tok_path = Path(options.tokenizer) if options.tokenizer else None
    pkt = export_llm.pack_prompt_mailbox(
        Path(options.model), options.prompt, seq=seq,
        temp=options.temp, max_gen=options.max_tokens, tokenizer_path=tok_path,
    )
    arena_put_bytes(fd, pkt, slot=options.slot, offset=cap - 4096, quiet=True)
    print(f"Sent prompt ({len(options.prompt)} chars, temp={options.temp}, max_tokens={options.max_tokens}) to TINY LLM")


APP_LIMIT = 256 * 1024


def registered_apps():
    return json.loads((Path(__file__).resolve().parents[1] / "apps/registry.json").read_text())["apps"]


def valid_install(tag, grants, label):
    arena_bits = grants & 0x007f0000
    base = grants & ~0x007f0000
    return (re.fullmatch(rb"[A-Z0-9]{4}", tag) and base & 1 and not base & ~0x3fc7
            and (not arena_bits or (base & 0x400 and (arena_bits >> 16) <= 82))
            and (not base & 0x800 or (base & 0x140) == 0x140)
            and (not base & 0x1000 or (base & 0x42) == 0x42)
            and (not base & 0x2000 or (base & 0x540) == 0x540)
            and (not base & 0x80 or base & 2)
            and re.fullmatch(rb"[A-Z0-9][A-Z0-9 ]{9}  ", label))


def check_app(data, install=False):
    if 32 < len(data) <= APP_LIMIT and len(data) % 4 == 0:
        header = struct.unpack_from("<4s5I4sI", data)
        tags = {a["tag"].encode().ljust(4, b"\0") for a in registered_apps()}
        if (header[2:5] == (0x08012000, len(data), 0x08012020)
                and (header[1], header[5]) in ((1, 320), (2, 16384))):
            if not install and header[0] == b"BPA1" and header[6] in tags and header[7] == 0:
                return
            if install and header[0] == b"BPA2" and len(data) > 32 + 56 and header[6] not in tags:
                label, *rows = struct.unpack_from("<12s11I", data, len(data) - 56)
                if valid_install(header[6], header[7], label) and 0 < max(rows) < 2048:
                    return
    if install:
        sys.exit("Expected an installable BloodPod app image (BPA2)")
    sys.exit("Expected a bundled BloodPod app image (BPA1)")


class InstalledApp(NamedTuple):
    slot: int
    tag: bytes
    grants: int
    label: str


def installed_apps(fd):
    try:
        data = control(fd, 0x7b, 0x4250, 0, 48)
    except BrokenPipeError:
        sys.exit("The running kernel does not support app installation")
    try:
        data += control(fd, 0x7b, 0x4250, 1, 48)
    except OSError as exc:
        if exc.errno != errno.EPIPE:
            raise
    apps = []
    for slot, tag, grants, label in struct.iter_unpack("<I4sI12s", data):
        empty = tag == bytes(4) and grants == 0 and label == bytes(12)
        if not 1 <= slot <= 15 or not (empty or valid_install(tag, grants, label)):
            sys.exit("Invalid installed app record")
        apps.append(InstalledApp(slot, tag, grants, "" if empty else label.decode().rstrip()))
    return apps


def remove_app(fd, tag):
    status(fd)
    if not re.fullmatch("[A-Z0-9]{4}", tag):
        sys.exit("Expected a four-character app tag")
    raw = tag.encode()
    if not any(app.tag == raw for app in installed_apps(fd)):
        sys.exit(f"{tag} is not installed in RAM")
    try:
        control(fd, 0x7c, *struct.unpack("<HH", raw), 0)
    except BrokenPipeError:
        sys.exit("Return to Home and release all touches before removing an app")
    except TimeoutError:
        pass
    if any(app.tag == raw for app in installed_apps(fd)):
        sys.exit("Removal not confirmed")
    print(f"Removed {tag} from Home")


def app_status(fd):
    try:
        report = control(fd, 0x79, 0x4250, 0, 24)
    except BrokenPipeError:
        sys.exit("The running kernel does not support app loading")
    magic, capacity, generation, published, crc, result = struct.unpack("<4s5I", report)
    if magic != b"BPL1" or capacity != APP_LIMIT:
        sys.exit("Unexpected app loader protocol")
    return generation, published, crc, result


def last_app_stop(fd):
    try:
        report = control(fd, 0x79, 0x4250, 1, 16)
    except BrokenPipeError:
        return  # Older builds only report the first frame.
    count, tag, when, code = struct.unpack("<I4sII", report)
    if count:
        reason = {3: "timer unavailable", 4: "undefined instruction or Blood trap",
                  5: "unexpected SVC", 6: "instruction abort", 7: "data abort",
                  10: "invalid display list", 12: "service denied",
                  13: "time budget exhausted"}.get(code, f"code {code}")
        name = tag.rstrip(b"\0").decode("ascii", errors="replace") or "Dashboard"
        print(f"Last app stop #{count}  {name}  {when}us  {reason}")


def launch_app(fd, data):
    status(fd)
    before, _, _, result = app_status(fd)
    if result == 1:
        sys.exit("Another app is starting")
    install = data[:4] == b"BPA2"
    if install and all(app.label and app.tag != data[24:28] for app in installed_apps(fd)):
        sys.exit("All RAM install slots are full. Update a matching tag or use remove-app TAG from Home.")
    upload = put(fd, transfer_info(fd), data)
    try:
        control(fd, 0x7a, upload.published, 0x4150, 0)
    except BrokenPipeError:
        sys.exit("App rejected or device busy")
    except TimeoutError:
        # The status stage may have been lost. Never start it twice.
        pass
    for _ in range(100):
        generation, published, crc, result = app_status(fd)
        if generation != before:
            if (generation, published, crc) != ((before + 1) & 0xffffffff, upload.published, upload.crc):
                sys.exit("Another app replaced this launch")
            if result == 2:
                if install:
                    print(f"Installed {data[-56:-44].decode().rstrip()} on Home until restart")
                else:
                    print(f"App {generation} running in RAM, first frame accepted")
                return
            if result == 12:
                sys.exit("App service request denied (code 12), previous image restored")
            if result != 1:
                sys.exit(f"App failed before its first frame (code {result}), previous image restored")
        time.sleep(0.02)
    sys.exit("No first frame confirmed")


def app_command(options):
    command = options.command
    data = None
    args = []
    if command in ("install-app", "run-app"):
        data = read_input(options.path, APP_LIMIT)
        check_app(data, command == "install-app")
        args = ["-"]
    elif command == "remove-app":
        args = [options.tag]
    node = device()
    if os.geteuid() != 0 and not os.access(node, os.W_OK):
        # Read the file as the developer. Elevate only for USB access.
        argv = ["sudo", sys.executable, "-I", str(Path(__file__).resolve()), command, *args]
        sys.exit(subprocess.run(argv, input=data).returncode)
    with node.open("r+b", buffering=0) as handle:
        if data is not None:
            return launch_app(handle, data)
        if command == "remove-app":
            return remove_app(handle, options.tag)
        status(handle)
        for app in installed_apps(handle):
            detail = f"{app.tag.decode()}  {app.label}" if app.label else "empty"
            print(f"Slot {app.slot}  {detail}")
        last_app_stop(handle)


def get(fd, info):
    if not info.published:
        sys.exit("No data published in RAM")
    data = bytearray()
    if info.length:
        use_bulk = True
        try:
            control(fd, 0x61, info.published, 0x8000, 0)
        except OSError as exc:
            if exc.errno != errno.EPIPE:
                raise
            use_bulk = False
        if use_bulk:
            if fd is not None:
                fcntl.ioctl(fd, 0x8004550f, bytearray(4))
            data.extend(bulk_in(fd, min(4096, info.length)))
            for offset in range(4096, info.length, 4096):
                size = min(4096, info.length - offset)
                control(fd, 0x61, info.published, 0x8000 | (offset // 4096), 0)
                data.extend(bulk_in(fd, size))
        else:
            for offset in range(0, info.length, 64):
                data.extend(control(fd, 0x64, info.published, offset // 64, min(64, info.length - offset)))
    if zlib.crc32(data) != info.crc:
        sys.exit("RAM download CRC32 mismatch")
    return data


def transfer(fd, options):
    status(fd)
    info = transfer_info(fd)
    if options.command == "transfer":
        print(f"Capacity {info.capacity:,} bytes")
        print(f"Published {info.length:,} bytes  CRC32 {info.crc:08X}" if info.published else "No published data")
        if info.pending:
            print(f"Pending {info.received:,}/{info.target:,} bytes  CRC32 {info.expected:08X}")
    elif options.command == "put":
        put(fd, info, read_input(options.path, info.capacity))
    else:
        write_output(options.path, get(fd, info))


class DiskEntry(NamedTuple):
    version: int
    slots: int
    capacity: int
    used: int
    length: int
    crc: int
    name: bytes
    tag: int
    result: int
    maximum: int
    slot: int


def ram_name(text):
    if not re.fullmatch(r"[A-Za-z0-9_-][A-Za-z0-9_.-]{0,19}", text):
        raise argparse.ArgumentTypeError("use 1–20 letters, digits, dots, underscores or hyphens, no leading dot")
    return text


def disk_entry(fd, slot):
    try:
        data = control(fd, 0x70, slot, 0x4452, 64)
    except OSError as exc:
        if exc.errno == errno.EPIPE:
            sys.exit("The running kernel does not support named RAM files.")
        raise
    magic, *fields = struct.unpack("<4s6I20s4I", data)
    entry = DiskEntry(*fields)
    name = entry.name.rstrip(b"\0")
    if (magic != b"BPD1" or not slot < entry.slots <= 64 or entry.slot != slot
            or not entry.length <= entry.used <= entry.capacity or entry.used % 4096
            or not entry.length <= entry.maximum <= min(entry.capacity, 65536*64)
            or (not name and (entry.length or entry.crc))
            or (name and not re.fullmatch(rb"[A-Za-z0-9_-][A-Za-z0-9_.-]{0,19}", name))):
        sys.exit("Invalid RAM directory report")
    return entry._replace(name=name)


def ram_files(fd, options):
    status(fd)
    first = disk_entry(fd, 0)
    entries = [first] + [disk_entry(fd, i) for i in range(1, first.slots)]
    if any(e.version != first.version for e in entries):
        sys.exit("RAM directory changed during listing")
    files = {e.name.decode("ascii"): e for e in entries if e.name}
    op = options.operation
    if op == "ls":
        for name, e in files.items():
            print(f"{e.length:>8,}  {e.crc:08X}  {name}")
        print(f"{len(files)}/{first.slots} files  {first.capacity-first.used:,} of {first.capacity:,} bytes free")
        return
    entry = files.get(options.name)
    if not entry and op in ("rename", "rm", "get"):
        sys.exit("RAM file not found")
    if op == "get":
        data = bytearray()
        for offset in range(0, entry.length, 64):
            data.extend(control(fd, 0x71, entry.slot, offset//64, min(64, entry.length-offset)))
        if disk_entry(fd, entry.slot).version != first.version or zlib.crc32(data) != entry.crc:
            sys.exit("RAM file changed or failed CRC32 verification")
        write_output(options.path, data)
        return

    upload = crc = 0
    if op == "put":
        info = transfer_info(fd)
        data = read_input(options.path, min(info.capacity, first.maximum))
        old = entry.length if entry else 0
        if not entry and len(files) == first.slots:
            sys.exit("RAM directory is full")
        if (len(data)+4095)//4096 > (first.capacity-first.used)//4096 + (old+4095)//4096:
            sys.exit("RAM disk is full")
        published = put(fd, info, data)
        upload, crc = published.published, published.crc
    else:
        fcntl.ioctl(fd, 0x8004550f, bytearray(4))
    tag = (time.monotonic_ns() & 0xffffffff) or 1
    action = {"create": 1, "put": 2, "rename": 3, "rm": 4}[op]
    bulk_out(fd, struct.pack("<6I20s20s", 0x3144fff0, tag, first.version, action, upload, crc,
                             options.name.encode(), getattr(options, "new_name", "").encode()))
    reply = disk_entry(fd, 0)
    if reply.tag != tag:
        sys.exit("Missing RAM file acknowledgement. Check ram ls before retrying.")
    errors = {1: "Invalid RAM command", 2: "RAM directory changed", 3: "RAM upload changed",
              4: "RAM disk is full", 5: "RAM directory is full", 6: "RAM file not found",
              7: "RAM file already exists"}
    if reply.result:
        sys.exit(errors.get(reply.result, "RAM file operation failed"))
    verb = {"create": "Created", "put": "Saved", "rename": "Renamed", "rm": "Removed"}[op]
    suffix = f" to {options.new_name}" if op == "rename" else ""
    print(f"{verb} {options.name}{suffix} in RAM")


def read_input(path, limit):
    if path == "-":
        data = sys.stdin.buffer.read(limit + 1)
    else:
        with Path(path).open("rb") as source:
            data = source.read(limit + 1)
    if len(data) > limit:
        sys.exit(f"Input exceeds the {limit:,}-byte RAM buffer")
    return data


def write_output(path, data):
    if path == "-":
        sys.stdout.buffer.write(data)
    else:
        Path(path).write_bytes(data)


class AudioSample(NamedTuple):
    phase: int
    result: int
    upload: int
    speaker: int
    chip: int
    frames: int
    elapsed: int
    detail: int


def audio_sample(fd):
    try:
        packet = control(fd, 0x6b, 0x4250, 0, 32)
    except OSError as exc:
        if exc.errno == errno.EPIPE:
            sys.exit("The running kernel does not support speaker playback.")
        raise
    sample = AudioSample(*struct.unpack("<8I", packet))
    if (sample.phase > 15 or sample.result > 13 or sample.speaker > 1
            or sample.frames > 65536
            or (sample.upload > 65535 and sample.upload != 0xffffffff)
            or sample.chip > 255):
        sys.exit("Invalid BloodPod audio report")
    return sample


def test_pcm(silent):
    # One 375 Hz sine, 2.7 s including 0.5 s raised-cosine fades.
    frames = 19200 if silent else 64800
    pcm = bytearray(frames * 4)
    if not silent:
        for i in range(frames):
            edge = min(12000, i, frames - 1 - i)
            gain = 0.5 - 0.5 * math.cos(math.pi * edge / 12000)
            value = round(16384 * gain * math.sin(math.tau * i / 64))
            struct.pack_into("<hh", pcm, i * 4, value, value)
    return bytes(pcm)


def audio(fd, options):
    status(fd)
    sample = audio_sample(fd)
    playing = options.command == "play"
    if playing:
        if sample.phase:
            sys.exit("Playback already active")
        info = transfer_info(fd)
        if options.path is not None:
            with Path(options.path).open("rb") as source:
                data = source.read(info.capacity + 1)
        else:
            data = test_pcm(options.silent)
        if not data or len(data) % 8 or len(data) > info.capacity:
            sys.exit("Expected 1 to 32,768 pairs of stereo PCM frames (8 bytes per pair)")
        put(fd, info, data)
        current = transfer_info(fd)
        if current.length != len(data) or current.crc != zlib.crc32(data):
            sys.exit("Published audio changed before playback")
        control(fd, 0x6a, current.published, 0x534c if options.silent else 0x5441, 0)
        if not options.silent:
            sample = audio_sample(fd)
            if sample.upload != current.published or not sample.speaker:
                sys.exit("Audio request changed")
            print("Ready on Home. Leave the headphone jack empty and tap PLAY SOUND on the iPod.")
            return
        deadline = time.monotonic() + 5
        while True:
            sample = audio_sample(fd)
            if sample.upload != current.published or sample.speaker:
                sys.exit("Audio request changed")
            if not sample.phase:
                break
            if time.monotonic() >= deadline:
                sys.exit(f"Playback still active in phase {sample.phase}")
            time.sleep(0.025)
    results = ("idle", "complete", "invalid PCM bank", "headphones detected", "clock gate failure",
               "hardware busy", "unknown codec", "I2C error", "DMA error", "DMA timeout", "DMA still active",
               "codec readback mismatch", "codec clock error", "audio pin readback mismatch")
    streaming = sample.upload == 0xffffffff
    mode = ("stream-speaker" if sample.speaker else "stream-silent") if streaming else (
        "speaker" if sample.speaker else "silent")
    state = f"phase {sample.phase}" if sample.phase else results[sample.result]
    if not streaming and sample.speaker and sample.upload and not sample.result and not sample.phase:
        state = "ready"
    print(f"Audio {state}  {mode}  codec {sample.chip:02X}  {sample.frames} frames  "
          f"DMA {sample.elapsed} us  detail {sample.detail:08X}")
    if not playing:
        try:
            st = struct.unpack("<8I", control(fd, 0x6b, 0x4250, 1, 32))
        except OSError as exc:
            if exc.errno != errno.EPIPE:
                raise
        else:
            owner, flags, aud, hp, blocks, underruns, st_code, bg_slices = st
            if owner or blocks or bg_slices:
                out = "headphones" if hp else ("speaker" if aud else "muted")
                bg = " bg" if flags & 2 else ""
                print(f"Stream slot {owner}  {out}{bg}  blocks {blocks}  "
                      f"underruns {underruns}  bg_slices {bg_slices}  status {st_code}")
    if playing and sample.result != 1:
        sys.exit("Playback failed")


class DisplaySample(NamedTuple):
    paints: int
    last: int
    peak: int
    layout: int
    partial: int
    flips: int
    wait: int
    mode: int
    bank: int
    time_us: int


def gpu_report(fd, index):
    count = 11 if index == 0 else 16
    report = struct.unpack(f"<{count}I", control(fd, 0x7e, 0x4250, index, 4 * count))
    result, before, active, after, lo, hi, revision, elapsed = report[:8]
    gates = f"gates {before:08X} -> {active:08X} -> {after:08X}"
    ids = f"IDs {lo:08X} {hi:08X}"
    rounded = False
    if index == 0:
        start, done, ack = report[8:]
        events = f"2D status {start:08X} -> {done:08X} -> {ack:08X}"
        valid = not start & 0xff0400 and done & 0x400 and not ack & 0x400
        label = "16x16 offscreen copy"
    elif index == 1:
        done, center, corner, mismatches, token, words, red, ack = report[8:]
        events = f"3D status {done:08X}  {red} red pixels  {mismatches} mismatches"
        valid = (done & 0x26c == 0x4c and not ack & 0x4c and center != corner
                 and not mismatches and 1 <= token <= 0xffff and words == 4096 and red == 1152)
        label = "64x64 offscreen triangle"
    else:
        start, done, ack, cpu, draw, _, _, mismatches = report[8:]
        mask = 0x400 if 6 <= index <= 9 else 0x4c
        faults = 0 if mask == 0x400 else 0x220
        events = f"sample {index}  status {start:08X} -> {done:08X} -> {ack:08X}"
        side = 16 << ((index-2) % 4)
        rounded = result == 17 and index >= 10 and 0 < mismatches <= side*side
        valid = (not start & (mask | faults | 0xff0000)
                 and done & (mask | faults) == mask and not ack & mask
                 and (not mismatches or rounded) and cpu and 0 < draw <= elapsed)
    if before != after:
        sys.exit(f"MBX clock restore failed, {gates}")
    if result and not rounded:
        errors = {1: "clock busy or divided", 2: "clock enable failed", 3: "unexpected IDs",
                  4: "wrapper reset timeout", 5: "lost response after reset",
                  6: "2D engine busy", 7: "2D timeout", 8: "2D completion stuck",
                  9: "GPU MMU timeout", 10: "offscreen copy mismatch",
                  11: "3D engine busy", 12: "render failed", 13: "3D completion stuck",
                  14: "triangle mismatch", 15: "guard overwritten", 16: "benchmark pixel mismatch"}
        detail = ""
        if result == 16 and index >= 2:
            detail = f", {report[15]} mismatches, CPU {report[13]:08X}, GPU {report[14]:08X}"
        sys.exit(f"MBX probe failed ({errors.get(result, result)}), {ids}, {gates}, {events}{detail}")
    if before & 0xe0 != 0xe0 or active != before ^ 0xe0 or (lo, hi) != (0xff, 0xffff) or not valid:
        sys.exit(f"Invalid MBX report, {ids}, {gates}, {events}")
    if index >= 2:
        return cpu, draw, elapsed, mismatches
    return (f"PowerVR MBX Lite  revision {revision:08X}  {ids}\n"
            f"{label} verified  {events}\n{gates}  probe {elapsed} us", report)


def gpu(fd, triangle=None):
    status(fd)
    message, report = gpu_report(fd, 0 if triangle is None else 1)
    if triangle is not None:
        write_output(triangle, capture_png(fd, 64, 64, report[12], report[13]))
    print(message, file=sys.stderr if triangle == "-" else sys.stdout)


def gpu_bench(fd):
    status(fd)
    print("Median of 5 draws in us. GPU draw includes command submission.")
    print("Operation    Size       CPU    GPU draw    GPU with setup    RGB differences")
    for index in range(2, 13):
        operation = ("Fill", "Sprite", "Tint")[(index-2)//4]
        side = 16 << ((index-2) % 4)
        samples = [gpu_report(fd, index) for _ in range(5)]
        if len({row[3] for row in samples}) != 1:
            sys.exit(f"Inconsistent pixel counts for {operation} {side}x{side}")
        cpu, draw, total, differences = (sorted(column)[2] for column in zip(*samples))
        pixels = f"{differences} rounded" if differences else "exact"
        print(f"{operation:<10} {side:3}x{side:<3} {cpu:7} {draw:11} {total:17}    {pixels}")


def motion(fd):
    status(fd)
    enabled, phase, chip, stamp, xyz, samples, fault = struct.unpack(
        "<7I", control(fd, 0x7d, 0x4250, 0, 28))
    phases = ("idle", "save", "configure", "verify", "settling", "read X", "read Y", "read Z",
              "restore", "check restore", "retry")
    if phase >= len(phases) or enabled > 1:
        sys.exit("Invalid motion report")
    print(f"Motion {phases[phase]}  requested={enabled}  id={chip & 255:02X}  "
          f"saved={chip >> 8 & 255:02X}  samples={samples}  fault={fault:08X}")
    if enabled and xyz & 0x80000000:
        x, y, z = struct.unpack("<bbb", xyz.to_bytes(4, "little")[:3])
        print(f"X {18*x:+d}  Y {-18*y:+d}  Z {-18*z:+d} mg  at {stamp} us")


def display_sample(fd):
    try:
        packet = control(fd, 0x68, 0x4250, 0, 40)
    except OSError as exc:
        if exc.errno == errno.EPIPE:
            sys.exit("The running kernel does not support display diagnostics.")
        raise
    sample = DisplaySample(*struct.unpack("<10I", packet))
    if (sample.mode > 2 or sample.bank > 1
            or max(sample.last, sample.layout, sample.partial) > sample.peak):
        sys.exit("Invalid BloodPod display report")
    return sample


def panel_status(fd):
    try:
        packet = control(fd, 0x68, 0x4250, 1, 32)
    except OSError as exc:
        if exc.errno == errno.EPIPE:
            return "Panel status unavailable on this kernel"
        raise
    phase, fault, sleeps, ctrl, scan, video, clock, status = struct.unpack("<8I", packet)
    phases = ("active", "display off", "sleep in", "stop clock", "stop scan",
              "stop controller", "asleep", "reset controller", "reset DSI", "configure link",
              "wait for stop", "enter ULPS", "exit ULPS", "settle lanes", "check lanes",
              "release panel", "panel NOP", "start clock", "start scan", "sleep out", "display on")
    if phase >= len(phases):
        sys.exit("Invalid BloodPod panel phase")
    return (f"Panel {phases[phase]}  sleeps {sleeps}  fault {fault:02X}  "
            f"CLCD {ctrl:08X}  scan {scan:08X}  video {video:08X}  "
            f"clock {clock:08X}  status {status:08X}")


def display(fd, seconds, bench):
    status(fd)
    current = display_sample(fd)
    if seconds:
        start = current
        time.sleep(seconds)
        current = display_sample(fd)
        elapsed = (current.time_us - start.time_us) & 0xffffffff
        if not elapsed:
            sys.exit("Display timer did not advance")
        paints = (current.paints - start.paints) & 0xffffffff
        flips = (current.flips - start.flips) & 0xffffffff
        print(f"{elapsed / 1e6:.2f} s  {paints * 1e6 / elapsed:.1f} paints/s  "
              f"{flips * 1e6 / elapsed:.1f} flips/s")
    mode = ("single buffer", "double buffer", "scan stalled, single buffer")[current.mode]
    print(f"{mode}  page {current.bank}  {current.paints} paints  {current.flips} flips  "
          f"last wait {current.wait} us")
    print(f"Paint time (us)  last {current.last}  peak {current.peak}  "
          f"last layout {current.layout}  last partial {current.partial}")
    print(panel_status(fd))
    if bench:
        for op, label in enumerate(("320x480 fill", "320x480 copy", "64x64 fill")):
            times = [struct.unpack("<I", control(fd, 0x69, 0x4250, op, 4))[0] for _ in range(5)]
            print(f"{label}  {sorted(times)[2]} us median")


class IdleSample(NamedTuple):
    time_us: int
    mode: int
    interrupts: int
    waits: int
    wait_us: int
    clock: int
    gates0: int
    gates1: int
    gates2: int
    gates3: int
    gates4: int
    period: int
    divider: int
    divided: int
    fault: int


def idle_sample(fd):
    try:
        packet = control(fd, 0x67, 0x4250, 0, 60)
    except OSError as exc:
        if exc.errno == errno.EPIPE:
            sys.exit("The running kernel does not support idle diagnostics.")
        raise
    sample = IdleSample(*struct.unpack("<15I", packet))
    if sample.mode != 1:
        sys.exit(f"IRQ idle unavailable (timer mode {sample.mode})")
    if sample.fault:
        sys.exit(f"Clock readback failed (fault {sample.fault}), slowdown disabled")
    if sample.period not in (1000, 8000) or sample.divider not in (1, 2, 5):
        sys.exit("Invalid BloodPod idle report")
    return sample


def idle(fd, seconds):
    status(fd)
    start = idle_sample(fd)
    time.sleep(seconds)
    end = idle_sample(fd)

    def delta(field):
        return (getattr(end, field) - getattr(start, field)) & 0xffffffff

    elapsed = delta("time_us")
    waited = delta("wait_us")
    waits = delta("waits")
    divided = delta("divided")
    if not elapsed or waited > elapsed or divided > waits:
        sys.exit("Inconsistent idle counters")
    print(f"{elapsed / 1e6:.2f} s  {delta('interrupts') * 1e6 / elapsed:.1f} IRQ/s  "
          f"{waits} waits  {divided} divided  wait + settle {waited * 100 / elapsed:.2f}%")
    print(f"Last interval {end.period} us  idle divider /{end.divider}  CLKCON0 {end.clock:08X}  "
          f"gates {end.gates0:08X} {end.gates1:08X} {end.gates2:08X} {end.gates3:08X} {end.gates4:08X}")


def brightness(fd):
    status(fd)
    try:
        packet = control(fd, 0x66, 0x4250, 0, 16)
    except OSError as exc:
        if exc.errno == errno.EPIPE:
            sys.exit("The running kernel does not support backlight diagnostics.")
        raise
    preferred, actual, mode, fault = struct.unpack("<4I", packet)
    modes = ("active", "idle", "asleep", "sleep pending", "waking")
    if preferred > 245 or actual > 245 or mode >= len(modes):
        sys.exit("Invalid BloodPod backlight report")
    if fault:
        sys.exit(f"Backlight unavailable (fault {fault:#x})")
    if not preferred:
        print("Backlight sampling")
        return
    print(f"Backlight {modes[mode]}  preferred {preferred}  last verified {actual}")


def battery(fd):
    status(fd)
    try:
        packet = control(fd, 0x65, 0x4250, 0, 20)
    except OSError as exc:
        if exc.errno == errno.EPIPE:
            sys.exit("The running kernel does not support battery diagnostics.")
        raise
    code, flags, mv, percent, sample = struct.unpack("<5I", packet)
    result = code & 255
    if (result > 4 or flags > 7 or percent > 100
            or (result == 1 and not 2500 < mv < 4500)
            or (result != 1 and (mv or percent))):
        sys.exit("Invalid BloodPod battery report")
    if result == 0:
        print("Battery sampling")
        return
    if result == 2:
        steps = ("unknown", "clock gated", "controller inactive", "register select",
                 "repeated start", "read address", "read byte", "ADC control", "stop")
        step = (code >> 8) & 255
        detail = steps[step] if step < len(steps) else "unknown"
        sys.exit(f"Battery unavailable (I2C {detail}, phase {code >> 16}, sample {sample})")
    if not flags & 1:
        power = "on battery"
    elif flags & 4:
        power = "USB power, charger timeout"
    elif flags & 2:
        power = "USB power, charging"
    else:
        power = "USB power, not charging"
    if result != 1:
        reason = "ADC timeout" if result == 3 else "invalid ADC reading"
        sys.exit(f"Battery unavailable ({reason}, sample {sample})  {power}")
    print(f"Battery {percent}% estimated  {mv} mV  {power}  sample {sample}")


def storage_result(result, ce, before, after):
    faults = ("ok", "clocks already in use", "clock enable failed", "sequencer busy",
              "buffer reset timeout", "controller reset timeout", "CE or write protection mismatch",
              "NAND reset timeout", "Read ID timeout", "address timeout", "data timeout",
              "FIFO timeout", "controller recovery failed", "clock restore failed",
              "missing or invalid NAND read program", "unsupported NAND geometry",
              "interrupt clear timeout", "sequencer error", "page read timeout",
              "page decode failed", "uncorrectable ECC", "blank", "reads disagree",
              "partition scan interrupted", "invalid VSVFL context", "invalid VSVFL reserve pool",
              "unsupported YAFTL context", "missing or out-of-range logical mapping",
              "no clean YAFTL slot", "wrong YAFTL directory", "wrong index page",
              "logical page identity mismatch", "unsupported GPT header", "GPT header CRC mismatch",
              "invalid GPT geometry", "invalid partition bounds or count", "GPT array CRC mismatch",
              "unexpected partition name")
    if result >= len(faults) or ce > 1:
        sys.exit("Invalid BloodPod storage report")
    if before != after:
        sys.exit(f"FMSS clock gates changed ({before:08X} -> {after:08X})")
    if result:
        sys.exit(f"FMSS CE{ce}: {faults[result]}")


def partitions(fd):
    status(fd)
    for step in range(1024):
        try:
            packet = control(fd, 0x6e, step, 0x504d, 64)
        except OSError as exc:
            if exc.errno == errno.EPIPE:
                sys.exit("Partition scan rejected. Check kernel support and wait for audio or user tests to finish.")
            raise
        result, ce, before, after, cursor, *fields = struct.unpack("<16I", packet)
        storage_result(result, ce, before, after)
        if before & 0x220 != 0x220 or cursor not in (0, step + 1):
            sys.exit("Invalid BloodPod partition scan progress")
        if not cursor:
            break
    else:
        sys.exit("Partition scan exceeded the read limit")
    gen0, gen1, count0, count1, slot, usn, pages, system, size, data, length = fields
    if (not min(gen0, gen1, usn, size, length) or max(count0, count1) > 384 or
            not 1 < system < system + size <= data < data + length <= pages <= 2**21):
        sys.exit("Invalid BloodPod partition map")
    print(f"VSVFL generations {gen0}/{gen1}  remapped blocks {count0}/{count1}")
    print(f"YAFTL slot {slot}  sequence {usn}  {pages:,} logical pages")
    print("Primary GPT verified  4,096 bytes per LBA")
    print(f"System  LBA {system:,}–{system+size-1:,}  {size*4096:,} bytes")
    print(f"Data    LBA {data:,}–{data+length-1:,}  {length*4096:,} bytes")


def nand_page(fd, ce, page):
    status(fd)
    try:
        packet = control(fd, 0x6d, page & 0xffff, 0x4e00 | (ce << 4) | (page >> 16), 64)
    except OSError as exc:
        if exc.errno == errno.EPIPE:
            sys.exit("NAND read rejected. Check kernel support and wait for audio or user tests to finish.")
        raise
    (result, selected, before, after, row, a, b, data, meta, marker,
     tag, kind, vendor, *blocks) = struct.unpack("<16I", packet)
    storage_result(0 if result == 21 else result, selected, before, after)
    names = ("", "NANDDRIVERSIGN", "DEVICEINFOBBT", "CX01 (YAFTL context)", "VFL context (both checksums valid)")
    if (selected != ce or row != page or before & 0x220 != 0x220 or marker >= len(names)
            or kind > 255 or any(block > 65535 for block in blocks)):
        sys.exit("Invalid BloodPod NAND page report")
    prefix = f"CE{ce} page {page}"
    if result == 21:
        if (a, b) != (0x20000000, 0x20000000):
            sys.exit("Inconsistent blank NAND report")
        print(f"{prefix}  blank on both reads")
        return
    if not (0 < a <= 0x1ffff and 0 < b <= 0x1ffff):
        sys.exit("Unexpected NAND correction status")
    # Bit n records a sector with n corrections, including bit 0 for clean.
    corrections = [st.bit_length() - 1 for st in (a, b)]
    label = names[marker]
    if marker == 1:
        sig = tag.to_bytes(4, "little")
        if sig[:1] in (b"1", b"2", b"4") and sig[3:] == b"C" and all(n in b"01" for n in sig[1:3]):
            label += f" {sig.decode()} " + ("VSVFL" if sig[1] == ord("1") else "VFL")
    elif marker == 4:
        label += f"  vendor {vendor:08X}  FTL type {tag:08X}  control blocks {blocks}"
    print(f"{prefix}  two reads matched  CRC32 {data:08X}  metadata {meta:08X}  "
          f"ECC max {corrections[0]}/{corrections[1]}  status {a:08X}/{b:08X}  type {kind:02X}  {label}".rstrip())


def storage(fd):
    status(fd)
    try:
        packet = control(fd, 0x6c, 0x4250, 0x4944, 32)
    except OSError as exc:
        if exc.errno == errno.EPIPE:
            sys.exit("Storage request rejected. Check kernel support and wait for audio or user tests to finish.")
        raise
    result, ce, before, after, first, second = struct.unpack("<4I8s8s", packet)
    storage_result(result, ce, before, after)
    if ce != 1 or before & 0x220 != 0x220:
        sys.exit("Incomplete BloodPod storage report")
    print("S5L8720 FMSS  NAND Read ID  clocks restored")
    vendors = {0x98: "Toshiba", 0xec: "Samsung", 0xad: "Hynix", 0x2c: "Micron", 0x89: "Intel"}
    valid = False
    for index, ident in enumerate((first, second)):
        if ident[0] in (0, 0xff) or len(set(ident)) == 1:
            label = "no valid ID"
        else:
            label = vendors.get(ident[0], "unknown manufacturer")
            valid = True
        print(f"CE{index}  {ident.hex(' ')}  {label}")
    if not valid:
        sys.exit("Neither chip select returned a usable ID")
    # Intel MD516, table 15. Match the public five-byte configuration
    # on both CEs. The other FIFO bytes are outside the defined ID.
    if first[:5] == second[:5] == bytes.fromhex("89 d7 d5 3e 78"):
        print("Intel MD516 family  8 GiB raw  2 chip selects × 4 GiB")
        print("4,096 data + 218 spare bytes/page  128 pages/block  512 KiB/block")
    else:
        print("Unrecognized geometry")


def spaces(fd):
    status(fd)
    words = list(struct.unpack("<14I", control(fd, 0x79, 0x4250, 2, 56)))
    try:
        words.extend(struct.unpack("<4I", control(fd, 0x79, 0x4250, 3, 16)))
    except OSError as exc:
        if exc.errno != errno.EPIPE:
            raise
    names = [a["name"] for a in registered_apps()] + [f"install-{i}" for i in range(1, 5)]
    any_live = False
    for slot in range(len(words) // 2):
        w0, w1 = words[slot * 2], words[slot * 2 + 1]
        if not (w0 >> 31):
            continue
        any_live = True
        asid = (w0 >> 16) & 0xff
        code_kib = (w0 & 0xffff) * 4
        arena_mib = w1 >> 16
        gen = w1 & 0xffff
        arena = f"  arena {arena_mib} MiB" if arena_mib else ""
        print(f"Slot {slot + 1}  {names[slot]:10}  ASID {asid:3}  code {code_kib:3} KiB  gen {gen}{arena}")
    if not any_live:
        print("No resident app address spaces")


def memory(fd, probe=False):
    status(fd)
    packet = control(fd, 0x57, 0x4250, 0, 56)
    ram, window, display, low, image, touch, bss, guard, *pairs = struct.unpack("<14I", packet)
    stacks = list(zip(("Panic", "IRQ", "SVC"), pairs[::2], pairs[1::2]))
    guards = guard * len(stacks)
    capacity = sum(size for _, size, _ in stacks)
    reserved = image + touch + bss + guards + capacity
    if (reserved > window or window + display + low > ram or bss < display
            or any(peak > size or size == 0 for _, size, peak in stacks)):
        sys.exit("Invalid BloodPod memory report")
    pool = None
    try:
        raw_pool = control(fd, 0x57, 0x4250, 1, 44)
        pool = struct.unpack("<11I", raw_pool) if len(raw_pool) == 44 else (*struct.unpack("<10I", raw_pool), 0)
    except OSError as exc:
        if exc.errno != errno.EPIPE:
            raise
    if pool:
        total, used, peak, allocs, low_base, low_bytes, high_base, high_bytes, cached_bss, uncached_dma, vfp_id = pool
        if (used > total or peak > total or low_bytes + high_bytes != total
                or window + total + display + low > ram or cached_bss + uncached_dma > bss):
            sys.exit("Invalid BloodPod physical pool report")
        unmanaged = ram - window - total - display - low
        print(f"RAM {ram:,} bytes   kernel windows {window:,}   managed pool {total:,}   guards/unmapped {unmanaged:,}")
        print(f"  pool  {used:,} / {total:,} bytes used (peak {peak:,}, allocs {allocs})")
        print(f"  ranges  {low_bytes // (1024 * 1024)} MiB @ {low_base:08X} + {high_bytes // (1024 * 1024)} MiB @ {high_base:08X}")
        print(f"  framebuffer {display:,}   low page {low:,}")
        if vfp_id:
            print(f"  VFP11 FPSID {vfp_id:08X}")
        print(f"Kernel {reserved:,} reserved   {window - reserved:,} available")
        print(f"  image {image:,}   touch reserve {touch:,}   BSS {bss:,} "
              f"(cached {cached_bss:,}, DMA {uncached_dma:,})")
    else:
        print(f"RAM {ram:,} bytes   kernel windows {window:,}   unmanaged {ram - window - display - low:,}")
        print(f"  framebuffer {display:,}   low page {low:,}")
        print(f"Kernel {reserved:,} reserved   {window - reserved:,} available")
        print(f"  image {image:,}   touch reserve {touch:,}   BSS {bss:,} "
              f"(includes {display:,} bytes for screenshots)")
    print(f"  stacks {capacity:,}   guards {guards:,}")
    for name, size, peak in reversed(stacks):
        print(f"  {name:5} peak {peak:>6,} / {size:>6,} bytes")
    if probe:
        ok, low_addr, high_addr, ttbr_addr, mib_addr, used_after = struct.unpack(
            "<6I", control(fd, 0x57, 0x4250, 2, 24))
        expected = pool[1] if pool else 0
        if ok != 1 or used_after != expected:
            sys.exit(f"Physical pool probe failed (ok={ok}, used_after={used_after}, expected={expected})")
        print(f"Pool probe OK  low={low_addr:08X}  high={high_addr:08X}  "
              f"16K={ttbr_addr:08X}  1M={mib_addr:08X}  used={used_after:,}")


def user_test(fd):
    status(fd)
    control(fd, 0x58, 0x4250, 0x7573, 0)
    deadline = time.monotonic() + 2
    while True:
        state, ticks, count, reason, pc, address, dfsr = struct.unpack(
            "<7I", control(fd, 0x59, 0x4250, 0, 28))
        if state != 1:
            break
        if time.monotonic() >= deadline:
            sys.exit("Timed out waiting for the user program")
        time.sleep(0.01)
    if state == 3:
        sys.exit("User test requires a working timer interrupt")
    details = (f"preemptions={ticks} iterations={count} exception={reason} "
               f"pc={pc:08X} address={address:08X} dfsr={dfsr:08X}")
    if state != 2 or not ticks or not count or reason != 7 or dfsr & 0xc0f != 15:
        sys.exit(f"User test failed (state={state}): {details}")
    print(f"User read blocked. {details}")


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


def png_chunk(kind, data):
    return struct.pack(">I", len(data)) + kind + data + struct.pack(">I", zlib.crc32(kind + data))


def screenshot(fd):
    status(fd)
    try:
        header = control(fd, 0x55, 0x4250, 0, 16)
    except OSError as exc:
        if exc.errno == errno.EPIPE:
            sys.exit("Screenshot request rejected. Check that the running kernel supports screenshots.")
        raise
    magic, width, height, token, words = struct.unpack("<4sHHII", header)
    if ((magic, width, height) != (b"BPS1", 320, 480) or
            not 1 <= token <= 0xffff or not 1 <= words <= width * height):
        sys.exit("Invalid BloodPod screenshot header")

    return capture_png(fd, width, height, token, words)


def capture_png(fd, width, height, token, words):
    # Bounds-check each run before expanding it, including across row edges.
    pixels = bytearray()
    expected = width * height * 3

    def unpack_runs(packet):
        for b, g, r, repeat in struct.iter_unpack("4B", packet):
            count = repeat + 1
            if len(pixels) + count * 3 > expected:
                sys.exit("Screenshot exceeds the display bounds")
            pixels.extend(bytes((r, g, b)) * count)

    use_bulk = True
    try:
        control(fd, 0x61, token, 0, 0)
    except OSError as exc:
        if exc.errno != errno.EPIPE:
            raise
        use_bulk = False
    if use_bulk:
        if fd is not None:
            fcntl.ioctl(fd, 0x8004550f, bytearray(4))
        unpack_runs(bulk_in(fd, min(1024, words) * 4))
        for offset in range(1024, words, 1024):
            size = min(1024, words - offset) * 4
            try:
                control(fd, 0x61, token, offset // 1024, 0)
            except OSError as exc:
                if exc.errno == errno.EPIPE:
                    sys.exit("Screenshot expired or was replaced. Capture again.")
                raise
            unpack_runs(bulk_in(fd, size))
    else:
        for offset in range(0, words, 16):
            size = min(16, words - offset) * 4
            try:
                packet = control(fd, 0x56, token, offset // 16, size)
            except OSError as exc:
                if exc.errno == errno.EPIPE:
                    sys.exit("Screenshot expired or was replaced. Capture again.")
                raise
            unpack_runs(packet)
    if len(pixels) != expected:
        sys.exit("Incomplete screenshot")

    stride = width * 3
    rows = b"".join(b"\0" + pixels[i:i + stride] for i in range(0, expected, stride))
    ihdr = struct.pack(">IIBBBBB", width, height, 8, 2, 0, 0, 0)
    return (b"\x89PNG\r\n\x1a\n" + png_chunk(b"IHDR", ihdr) +
            png_chunk(b"IDAT", zlib.compress(rows)) + png_chunk(b"IEND", b""))


BUTTONS = {"home": 8, "power": 4, "volume-up": 1, "volume-down": 2}


def input_state(fd):
    try:
        held, result, view = struct.unpack("<3I", control(fd, 0x5f, 0x4250, 0, 12))
    except OSError as exc:
        if exc.errno == errno.EPIPE:
            sys.exit("The running kernel does not support USB input.")
        raise
    screen = {0: "Home", 0x100: "Console", 0x200: "System", 0x400000: "Files", 0x20000000: "Deck"}.get(view & ~0xc00)
    slot = (view & ~0xc00) >> 4
    if not screen and view & 15 == 0 and 1 <= slot <= 15:
        apps = registered_apps()
        if slot <= len(apps) and apps[slot-1]["route"] == "grid":
            screen = apps[slot-1]["name"].capitalize()
        elif slot > len(apps):
            screen = next((app.label for app in installed_apps(fd) if app.slot == slot), None)
    if not screen or result > 2:
        sys.exit("Invalid BloodPod input state")
    if view & 0x400:
        screen += " (restart prompt)" if view & 0x800 else " (power menu)"
    return held, result, screen


def drive(fd, options):
    status(fd)
    held, _, screen = input_state(fd)
    if options.command == "screen":
        return screen
    if held:
        sys.exit("Another USB gesture is active")
    if options.command == "press":
        start = BUTTONS[options.button]
        control(fd, 0x5c, start, 0, 0)
    else:
        start = 0x80000000 | (options.x << 16) | options.y
        control(fd, 0x5a, options.x, options.y, 0)
    active = True
    try:
        held, result, _ = input_state(fd)
        if held != start or result:
            active = False
            sys.exit("USB input interrupted by local input or startup")
        if options.command == "drag":
            steps = (options.ms + 15) // 16
            begin = time.monotonic()
            for step in range(1, steps + 1):
                target = begin + options.ms * step / (1000 * steps)
                time.sleep(max(0, target - time.monotonic()))
                x = options.x + (options.end_x - options.x) * step // steps
                y = options.y + (options.end_y - options.y) * step // steps
                control(fd, 0x5b, x, y, 0)
        else:
            time.sleep(options.ms / 1000)
        control(fd, 0x5d, 0x4250, 0, 0)
        active = False
    except OSError as exc:
        if exc.errno == errno.EPIPE:
            sys.exit("USB input interrupted or expired")
        raise
    finally:
        if active:
            try:
                control(fd, 0x5e, 0x4250, 0, 0)
            except OSError:
                pass  # A lost connection also expires on the device.
    held, result, screen = input_state(fd)
    if result == 2:
        sys.exit("USB input cannot confirm a restart. Use the restart command.")
    if held or result:
        sys.exit("USB gesture did not complete")
    return screen


def bounded(low, high):
    def parse(value):
        number = int(value)
        if not low <= number <= high:
            raise argparse.ArgumentTypeError(f"expected {low} to {high}")
        return number
    return parse


def arguments(argv=None):
    parser = argparse.ArgumentParser(description=__doc__)
    commands = parser.add_subparsers(dest="command", required=True)
    app = commands.add_parser("run-app", help="replace a bundled app in RAM and wait for its first frame")
    app.add_argument("path")
    install = commands.add_parser("install-app", help="install or update a standalone app on Home until restart")
    install.add_argument("path")
    commands.add_parser("apps", help="list RAM install slots")
    commands.add_parser("spaces", help="list resident per-app address spaces and ASIDs")
    remove = commands.add_parser("remove-app", help="free a RAM install slot while on Home")
    remove.add_argument("tag")
    companion = commands.add_parser("deck", help="start the Linux desktop companion")
    companion.add_argument("--session", action="store_true", help=argparse.SUPPRESS)
    for name in ("log", "follow", "timer", "user-test", "restart"):
        commands.add_parser(name)
    mem_cmd = commands.add_parser("memory", help="show RAM reservations, managed pool and stack peaks")
    mem_cmd.add_argument("--probe", action="store_true", help="allocate, verify and free test pages across both physical pools")
    commands.add_parser("storage", help="temporarily clock FMSS and read NAND IDs on CE0 and CE1")
    commands.add_parser("partitions", help="resolve the read-only VSVFL and YAFTL map and check the GPT")
    page = commands.add_parser("nand-page", help="compare two ECC reads without returning raw data")
    page.add_argument("ce", type=bounded(0, 1))
    page.add_argument("page", type=bounded(0, 1048575))
    commands.add_parser("audio", help="read speaker and DMA status")
    play = commands.add_parser("play", help="load a RAM clip for the Play Sound button on Home")
    source = play.add_mutually_exclusive_group(required=True)
    source.add_argument("--silent", action="store_true", help="test DMA with the speaker disabled")
    source.add_argument("--tone", action="store_true", help="load one faded 375 Hz test tone")
    source.add_argument("path", nargs="?", help="24 kHz stereo signed 16-bit little-endian raw PCM")
    render = commands.add_parser("display", help="show paint timings and buffer switches")
    render.add_argument("--seconds", type=bounded(1, 60), help="measure live paints and flips per second")
    render.add_argument("--bench", action="store_true", help="time fills and copies in screenshot RAM")
    measure = commands.add_parser("idle", help="sample interrupt rate and time in the wait loop")
    measure.add_argument("--seconds", type=bounded(1, 60), default=5)
    commands.add_parser("brightness", help="show preferred and verified backlight levels")
    commands.add_parser("motion", help="read the foreground accelerometer sample and sensor state")
    probe = commands.add_parser("gpu", help="verify or benchmark the iPod GPU in offscreen RAM")
    mode = probe.add_mutually_exclusive_group()
    mode.add_argument("--bench", action="store_true", help="compare CPU and GPU fills, sprite copies and tints")
    mode.add_argument("--triangle", metavar="PNG", help="instead render a triangle and save it to a path or -")
    commands.add_parser("battery", help="show voltage, estimated capacity and charger status")
    commands.add_parser("screenshot").add_argument("output", help="PNG path, or - for stdout")
    ram = commands.add_parser("ram", help="manage named files on the volatile RAM disk")
    operations = ram.add_subparsers(dest="operation", required=True)
    operations.add_parser("ls", help="list files, checksums and free space")
    for name in ("create", "rm", "rename", "put", "get"):
        sub = operations.add_parser(name)
        if name == "put":
            sub.add_argument("path", help="local source or - for stdin, replaces the RAM transfer buffer")
        sub.add_argument("name", type=ram_name, help="RAM file name")
        if name == "get":
            sub.add_argument("path", help="local destination or - for stdout")
        if name == "rename":
            sub.add_argument("new_name", type=ram_name)
    commands.add_parser("transfer", help="show RAM buffer and upload progress")
    commands.add_parser("arena-status", help="show direct high-speed Arena stream status")
    aput = commands.add_parser("arena-put", help="stream a file directly into a resident app Arena")
    aput.add_argument("path", help="local file to upload")
    aput.add_argument("--slot", type=bounded(0, 15), default=0, help="1-based app slot (0 = active foreground app)")
    aput.add_argument("--offset", type=int, default=0, help="4-byte aligned byte offset in Arena")
    llml = commands.add_parser("llm-load", help="stream a BPLM model into the active TINY LLM Arena")
    llml.add_argument("model", help="path to .bplm model file")
    llml.add_argument("--slot", type=bounded(0, 15), default=0, help="1-based app slot (0 = active foreground app)")
    llmp = commands.add_parser("llm-prompt", help="send a tokenized prompt into the running TINY LLM Arena mailbox")
    llmp.add_argument("model", help="path to .bplm model file (for vocab/chat template)")
    llmp.add_argument("prompt", help="prompt text to run on the iPod")
    llmp.add_argument("--tokenizer", help="optional tokenizer.json or tokenizer.bin for exact BPE")
    llmp.add_argument("--temp", type=float, default=0.0, help="sampling temperature (0.0 = greedy)")
    llmp.add_argument("--max-tokens", type=bounded(1, 200), default=96)
    llmp.add_argument("--slot", type=bounded(0, 15), default=0)
    commands.add_parser("put", help="upload or resume into RAM").add_argument("path", help="file or - for stdin")
    commands.add_parser("get", help="download verified RAM data").add_argument("path", help="file or - for stdout")
    commands.add_parser("screen", help="print the current screen and restart prompt state")
    tap = commands.add_parser("tap", help="tap a portrait pixel")
    drag = commands.add_parser("drag", help="drag between two portrait pixels")
    press = commands.add_parser("press", help="press and release a button")
    press.add_argument("button", choices=BUTTONS)
    for command in (tap, drag):
        command.add_argument("x", type=bounded(0, 319))
        command.add_argument("y", type=bounded(0, 479))
    drag.add_argument("end_x", type=bounded(0, 319))
    drag.add_argument("end_y", type=bounded(0, 479))
    tap.add_argument("--ms", type=bounded(1, 1500), default=80, help="hold time (1–1500 ms)")
    press.add_argument("--ms", type=bounded(1, 2500), default=80, help="hold time (up to 1500 ms, 2500 for Power)")
    drag.add_argument("--ms", type=bounded(1, 10000), default=350, help="duration (1–10000 ms)")
    args = parser.parse_args(argv)
    if args.command == "press" and args.button != "power" and args.ms > 1500:
        parser.error("only Power can be held longer than 1500 ms")
    return args


def cpu_sensor():
    for chip in sorted(Path("/sys/class/hwmon").glob("hwmon*")):
        try:
            if (chip / "name").read_text().strip() in {"k10temp", "coretemp", "zenpower", "cpu_thermal"}:
                for sensor in sorted(chip.glob("temp*_input")):
                    if os.access(sensor, os.R_OK):
                        return str(sensor)
        except OSError:
            continue
    return ""


# EX_TEMPFAIL signals a lost USB session. Other failures (wrong firmware,
# permissions, a second companion) must be reported, not retried forever.
RECONNECT = 75


def watch_deck():
    while True:
        path = device(optional=True)
        if path is not None:
            command = [sys.executable, "-I", str(Path(__file__).resolve()), "deck", "--session"]
            if os.geteuid() != 0 and not os.access(path, os.W_OK):
                command.insert(0, "sudo")
            result = subprocess.call(command)
            if result == 0:
                return
            if result != RECONNECT:
                sys.exit(result)
        time.sleep(0.5)


def deck_session():
    # Rediscover after sudo. A device can disappear even between the
    # sysfs scan, opening the node and the first descriptor request.
    try:
        path = device(optional=True)
        if path is None:
            sys.exit(RECONNECT)
        with path.open("r+b", buffering=0) as handle:
            deck(handle)
    except OSError as exc:
        if exc.errno in (errno.ENOENT, errno.ENODEV, errno.ESHUTDOWN, errno.ETIMEDOUT, errno.EIO):
            sys.exit(RECONNECT)
        raise


def deck(handle):
    status(handle)
    try:
        fcntl.flock(handle, fcntl.LOCK_EX | fcntl.LOCK_NB)
    except BlockingIOError:
        sys.exit("A Deck companion is already running.")
    # sudo is only needed to open usbfs. Drop all elevated credentials
    # before reading the profile or running the companion.
    if os.geteuid() == 0:
        uid = int(os.environ.get("SUDO_UID", 0))
        if not uid:
            sys.exit("Run make deck as a regular user.")
        user = pwd.getpwuid(uid)
        os.initgroups(user.pw_name, user.pw_gid)
        os.setgid(user.pw_gid)
        os.setuid(uid)
        os.environ.update(HOME=user.pw_dir, USER=user.pw_name, LOGNAME=user.pw_name,
                          PATH=f"{user.pw_dir}/.local/bin:{user.pw_dir}/.blood/bin:" + os.environ["PATH"])
    os.chdir(Path(__file__).resolve().parents[1])
    os.set_inheritable(handle.fileno(), True)
    profile = Path(".local/deck.json")
    try:
        os.execv("build/bloodpod-deck", ["bloodpod-deck", str(handle.fileno()), cpu_sensor(),
                                          str(profile) if profile.exists() else ""])
    except FileNotFoundError:
        sys.exit("Build the companion with make companion first.")


def main():
    options = arguments()
    command = options.command
    if command in ("run-app", "install-app", "apps", "remove-app"):
        return app_command(options)
    if command == "deck":
        if options.session:
            return deck_session()
        print("Watching for BloodPod. Ctrl-C stops the companion.", file=sys.stderr)
        return watch_deck()
    with device().open("r+b", buffering=0) as handle:
        if command in ("tap", "drag", "press", "screen"):
            print(drive(handle, options))
        elif command == "ram":
            ram_files(handle, options)
        elif command in ("transfer", "put", "get"):
            transfer(handle, options)
        elif command == "arena-status":
            arena_status(handle)
        elif command == "arena-put":
            arena_put_file(handle, options.path, slot=options.slot, offset=options.offset)
        elif command == "llm-load":
            llm_load_model(handle, options.model, slot=options.slot)
        elif command == "llm-prompt":
            llm_send_prompt(handle, options)
        elif command in ("play", "audio"):
            audio(handle, options)
        elif command == "display":
            display(handle, options.seconds, options.bench)
        elif command == "idle":
            idle(handle, options.seconds)
        elif command == "brightness":
            brightness(handle)
        elif command == "motion":
            motion(handle)
        elif command == "gpu":
            if options.bench:
                gpu_bench(handle)
            else:
                gpu(handle, options.triangle)
        elif command == "battery":
            battery(handle)
        elif command == "timer":
            status(handle)
            now, mode, ticks, waits, latch = struct.unpack("<5I", control(handle, 0x54, 0x4250, 0, 20))
            names = ("probing", "idle", "timeout", "missed", "unexpected", "stuck")
            label = names[mode] if mode < len(names) else f"unknown({mode})"
            print(f"timer={now}us mode={label} irqs={ticks} waits={waits} latch={latch:08X}")
        elif command == "partitions":
            partitions(handle)
        elif command == "nand-page":
            nand_page(handle, options.ce, options.page)
        elif command == "storage":
            storage(handle)
        elif command == "memory":
            memory(handle, probe=options.probe)
        elif command == "spaces":
            spaces(handle)
        elif command == "screenshot":
            write_output(options.output, screenshot(handle))
        elif command == "user-test":
            user_test(handle)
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
        sys.exit(130)
    except OSError as error:
        sys.exit(f"USB diagnostics failed: {error}")
