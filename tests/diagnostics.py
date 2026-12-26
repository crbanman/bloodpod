"""Exercise USB reports without opening hardware."""
import contextlib
import errno
import io
import runpy
import struct
from unittest.mock import patch

reader = runpy.run_path("tools/bloodpod.py")
calls = []


def busy_ring(fd, request, value, index, size):
    calls.append(request)
    if request == 0x51:
        head = 64 if len(calls) == 1 else 66
        return struct.pack("<4s7I", b"BPOD", 1, 0, head, 64, 0, 0, 0)
    assert request == 0x52 and index == 0 and size == 48
    if value <= 2:
        raise BrokenPipeError(errno.EPIPE, "overwritten")
    return struct.pack("<8I16s", value, 0, 2, 0x40140000, 0x1eb, 1, 350, 100, bytes(16))


stream = reader["stream"]
output = io.StringIO()
with patch.dict(stream.__globals__, control=busy_ring), contextlib.redirect_stdout(output):
    stream(None, False)
lines = output.getvalue().splitlines()
assert lines[1] == "Lost 2 events during read"
assert [int(line.split()[0]) for line in lines[2:]] == list(range(3, 65))
assert "detail=40140000 cmd=EB/1" in lines[-1]


def memory_packet(fd, request, value, index, size):
    if request == 0x51:
        return struct.pack("<4s7I", b"BPOD", 1, 0, 0, 0, 0, 0, 0)
    assert (request, value, index, size) == (0x57, 0x4250, 0, 56)
    return struct.pack("<14I", 131072, 32768, 1024, 4096, 4000, 2000, 2048, 8, 4096, 0, 4096, 96, 16384, 512)


memory = reader["memory"]
output = io.StringIO()
with patch.dict(memory.__globals__, control=memory_packet), contextlib.redirect_stdout(output):
    memory(None)
report = output.getvalue()
assert "unmanaged 93,184" in report
assert "32,648 reserved" in report and "120 available" in report
assert "SVC peak 512 / 16,384 bytes" in " ".join(report.split())
