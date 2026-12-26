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


def user_packet(fd, request, value, index, size):
    if request == 0x51:
        return struct.pack("<4s7I", b"BPOD", 1, 0, 0, 0, 0, 0, 0)
    if request == 0x58:
        assert (value, index, size) == (0x4250, 0x7573, 0)
        return b""
    assert (request, value, index, size) == (0x59, 0x4250, 0, 28)
    return struct.pack("<7I", next(states), 1, 1234, 7, 0x801105c, 0x802f04c, 15)


user_test = reader["user_test"]
states = iter([1, 2, 3])
output = io.StringIO()
with patch.dict(user_test.__globals__, control=user_packet), contextlib.redirect_stdout(output):
    user_test(None)
    assert "preemptions=1 iterations=1234" in output.getvalue()
    try:
        user_test(None)
    except SystemExit as exc:
        assert "timer interrupt" in str(exc)
    else:
        raise AssertionError("Accepted a user test without timer interrupts")


# Check the actual CLI parser, packet order and drag endpoint without USB.
drive = reader["drive"]
arguments = reader["arguments"]
packets = []


def gesture_packet(fd, request, value, index, size):
    if request == 0x51:
        return struct.pack("<4s7I", b"BPOD", 1, 0, 0, 0, 0, 0, 0)
    if request == 0x5f:
        assert (value, index, size) == (0x4250, 0, 12)
        return struct.pack("<3I", next(samples), 0, 0x500)
    assert size == 0
    packets.append((request, value, index))
    return b""


with patch.dict(drive.__globals__, control=gesture_packet):
    samples = iter([0, 0x813f01df, 0])
    with patch("time.sleep"):
        assert drive(None, arguments("drag 319 479 0 0 --ms 32".split())) == "Console (restart prompt)"
    assert packets == [(0x5a, 319, 479), (0x5b, 159, 239), (0x5b, 0, 0), (0x5d, 0x4250, 0)]
    samples = iter([0, 4])
    with patch("time.sleep", side_effect=KeyboardInterrupt):
        try:
            drive(None, arguments(["press", "power"]))
        except KeyboardInterrupt:
            pass
        else:
            raise AssertionError("Interrupted button hold completed")
    assert packets[-2:] == [(0x5c, 4, 0), (0x5e, 0x4250, 0)]
