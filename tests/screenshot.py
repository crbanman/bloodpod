"""Replay the ARM capture through the host and compare every PNG pixel."""
import errno
from pathlib import Path
import runpy
import struct
from unittest.mock import patch
import zlib

mod = runpy.run_path("tools/bloodpod.py")
screenshot = mod["screenshot"]
capture = Path("build/screen.bin").read_bytes()
raw = Path("build/screen.xrgb").read_bytes()


def legacy_packet(fd, request, value, index, size):
    if request == 0x51:
        return struct.pack("<4s7I", b"BPOD", 1, 0, 0, 0, 0, 0, 0)
    if request == 0x55:
        assert (value, index, size) == (0x4250, 0, 16)
        return capture[:16]
    if request == 0x61:
        raise OSError(errno.EPIPE, "legacy kernel without bulk IN")
    assert request == 0x56 and value == 1
    offset = 16 + index * 64
    assert size == min(64, len(capture) - offset)
    return capture[offset:offset + size]


armed = []


def bulk_packet(fd, request, value, index, size):
    if request == 0x51:
        return struct.pack("<4s7I", b"BPOD", 1, 0, 0, 0, 0, 0, 0)
    if request == 0x55:
        assert (value, index, size) == (0x4250, 0, 16)
        return capture[:16]
    assert request == 0x61 and value == 1 and size == 0
    armed.append(index)
    return b""


def bulk_read(fd, size):
    chunk = armed.pop(0)
    offset = 16 + chunk * 4096
    assert size == min(4096, len(capture) - offset)
    return capture[offset:offset + size]


with patch.dict(screenshot.__globals__, control=legacy_packet):
    png = screenshot(None)
with patch.dict(screenshot.__globals__, control=bulk_packet, bulk_in=bulk_read):
    png_bulk = screenshot(None)
assert png == png_bulk
assert png[:8] == b"\x89PNG\r\n\x1a\n"
assert struct.unpack_from(">IIBB", png, 16) == (320, 480, 8, 2)
assert png[37:41] == b"IDAT"
rows = zlib.decompress(png[41:41 + struct.unpack_from(">I", png, 33)[0]])
assert len(rows) == 480 * 961
for y in range(480):
    row = rows[y * 961:(y + 1) * 961]
    assert row[0] == 0
    for channel in range(3):
        assert row[1 + channel::3] == raw[y * 1280 + 2 - channel:(y + 1) * 1280:4]
