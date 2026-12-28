"""Exercise USB reports without opening hardware."""
import argparse
import contextlib
import ctypes
import errno
import io
import runpy
import struct
import zlib
from unittest.mock import Mock, patch
from pathlib import Path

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
    if (request, value, index, size) == (0x57, 0x4250, 0, 56):
        return struct.pack("<14I", 131072, 32768, 1024, 4096, 4000, 2000, 2048, 8, 4096, 0, 4096, 96, 16384, 512)
    if (request, value, index, size) == (0x57, 0x4250, 1, 44):
        return struct.pack("<11I", 65536, 4096, 8192, 3, 0x08400000, 16384, 0x0a800000, 49152, 1024, 1024, 0x410120b4)
    assert (request, value, index, size) == (0x57, 0x4250, 2, 24)
    return struct.pack("<6I", 1, 0x08400000, 0x0a800000, 0x08404000, 0x08500000, 4096)


memory = reader["memory"]
output = io.StringIO()
with patch.dict(memory.__globals__, control=memory_packet), contextlib.redirect_stdout(output):
    memory(None, probe=True)
report = output.getvalue()
assert "managed pool 65,536" in report
assert "guards/unmapped 27,648" in report
assert "VFP11 FPSID 410120B4" in report
assert "cached 1,024, DMA 1,024" in report
assert "32,648 reserved" in report and "120 available" in report
assert "SVC peak 512 / 16,384 bytes" in " ".join(report.split())
assert "Pool probe OK" in report


def spaces_packet(fd, request, value, index, size):
    if request == 0x51:
        return struct.pack("<4s7I", b"BPOD", 1, 0, 0, 0, 0, 0, 0)
    if index == 3:
        assert (request, value, size) == (0x79, 0x4250, 16)
        return struct.pack("<4I", (1 << 31) | (5 << 16) | 2, (1 << 16) | 3, 0, 0)
    assert (request, value, index, size) == (0x79, 0x4250, 2, 56)
    words = [0] * 14
    words[8] = (1 << 31) | (3 << 16) | 3   # slot 5 (flux): ASID 3, 12 KiB code
    words[9] = 1
    words[10] = (1 << 31) | (4 << 16) | 2  # slot 6 (install-1): ASID 4, 8 KiB code, 4 MiB arena
    words[11] = (4 << 16) | 2
    return struct.pack("<14I", *words)


spaces = reader["spaces"]
output = io.StringIO()
with patch.dict(spaces.__globals__, control=spaces_packet), contextlib.redirect_stdout(output):
    spaces(None)
spaces_report = output.getvalue()
assert "Slot 5  flux" in spaces_report and "ASID   3" in spaces_report
assert "Slot 6  install-1" in spaces_report and "arena 4 MiB" in spaces_report
assert "Slot 8  install-3" in spaces_report and "arena 1 MiB" in spaces_report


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


with patch.dict(drive.__globals__, control=Mock(return_value=struct.pack("<3I", 0, 0, 0x450))):
    assert reader["input_state"](None) == (0, 0, "Flux (power menu)")


def gesture_packet(fd, request, value, index, size):
    if request == 0x51:
        return struct.pack("<4s7I", b"BPOD", 1, 0, 0, 0, 0, 0, 0)
    if request == 0x5f:
        assert (value, index, size) == (0x4250, 0, 12)
        return struct.pack("<3I", next(samples), 0, 0xd00)
    assert size == 0
    packets.append((request, value, index))
    return b""


with patch.dict(drive.__globals__, control=gesture_packet):
    samples = iter([0, 0x813f01df, 0])
    with patch("time.sleep"):
        assert drive(None, arguments("drag 319 479 0 0 --ms 32".split())) == "Console (restart prompt)"
    assert packets == [(0x5a, 319, 479), (0x5b, 159, 239), (0x5b, 0, 0), (0x5d, 0x4250, 0)]
    samples = iter([0, 4, 0])
    with patch("time.sleep") as hold:
        drive(None, arguments("press power --ms 2200".split()))
        hold.assert_called_once_with(2.2)
    samples = iter([0, 4])
    with patch("time.sleep", side_effect=KeyboardInterrupt):
        try:
            drive(None, arguments(["press", "power"]))
        except KeyboardInterrupt:
            pass
        else:
            raise AssertionError("Interrupted button hold completed")
    assert packets[-2:] == [(0x5c, 4, 0), (0x5e, 0x4250, 0)]


# Exercise USBDEVFS_BULK framing and control reads, including a binary tail.
data = bytes(range(64)) + b"\xff\0x"
crc = zlib.crc32(data)
prefix = zlib.crc32(data[:60])
info = reader["Transfer"](128, 0, 0, 0, 7, len(data), crc, 60, prefix)
complete = reader["Transfer"](128, 7, len(data), crc, 0, 0, 0, 0, 0)


def ram_packet(fd, ioctl, setup):
    if ioctl == 0x8004550f:
        assert setup == bytes(4)
        return 0
    if ioctl & 0xffff == 0x5502:
        endpoint, size, _, address = struct.unpack("@IIIP", setup)
        assert endpoint == 2 and size <= 64
        packets.append(ctypes.string_at(address, size))
        return size
    direction, request, value, index, size, _, address = struct.unpack("@BBHHHIP", setup)
    if direction == 0x40:
        if request == 0x61:
            raise OSError(errno.EPIPE, "legacy kernel without bulk IN")
        packets.append((request, value, index, ctypes.string_at(address, size)))
    else:
        assert direction == 0xc0
        if request == 0x60 and index == 1:
            raise OSError(errno.EPIPE, "legacy 60-byte kernel")
        if request == 0x60:
            result = struct.pack("<4s9I", b"BPR1", *next(reports))
        else:
            assert (request, value) == (0x64, 7)
            result = data[index * 64:][:64]
        assert len(result) == size
        ctypes.memmove(address, result, size)
    return size


with patch("fcntl.ioctl", side_effect=ram_packet), contextlib.redirect_stdout(io.StringIO()):
    packets.clear()
    reports = iter([complete])
    reader["put"](None, info, data)
    assert packets == [struct.pack("<HH", 1, 7) + data[60:], (0x63, 7, 0, b"")]
    assert reader["get"](None, complete) == data
    # High-speed bulk IN download (0x61 + EP1 IN 0x81) transfers 4 KiB chunks.
    big = bytes((i * 37 + 11) & 255 for i in range(5000))
    big_info = complete._replace(published=9, length=len(big), crc=zlib.crc32(big))
    armed_chunks = []

    def arm_bulk(fd, req, val, idx, sz):
        assert (req, val, sz) == (0x61, 9, 0) and idx & 0x8000
        armed_chunks.append(idx & 0x7fff)
        return b""

    with patch.dict(reader["get"].__globals__, control=arm_bulk,
                    bulk_in=lambda fd, sz: big[armed_chunks.pop(0) * 4096:][:sz]):
        assert reader["get"](None, big_info) == big
    try:
        reader["get"](None, complete._replace(crc=crc ^ 1))
    except SystemExit as exc:
        assert "CRC32" in str(exc)
    else:
        raise AssertionError("Returned unverified bytes")

    # A matching target with a corrupt prefix requires a fresh upload.
    packets.clear()
    reports = iter([info._replace(pending=8, received=0, prefix=0), complete._replace(published=8)])
    reader["put"](None, info._replace(prefix=prefix ^ 1), data)
    assert packets == [struct.pack("<III", 0x4250, len(data), crc),
                       struct.pack("<HH", 0, 8) + data[:60],
                       struct.pack("<HH", 1, 8) + data[60:], (0x63, 8, 0, b"")]

# Verify High-Speed 4080-byte bulk bursts and automatic 512-byte boundary splits.
hs_data = bytes((i * 37 + 5) & 255 for i in range(4080 + 508))
hs_crc = zlib.crc32(hs_data)
hs_base = info._replace(capacity=65536, pending=0, target=0, expected=0, received=0, prefix=0)
hs_start = hs_base._replace(pending=9, target=len(hs_data), expected=hs_crc)
hs_done = hs_base._replace(published=9, length=len(hs_data), crc=hs_crc)
hs_packets = []


def hs_ram_packet(fd, ioctl, setup):
    if ioctl == 0x8004550f:
        return 0
    if ioctl & 0xffff == 0x5502:
        endpoint, size, _, address = struct.unpack("@IIIP", setup)
        assert endpoint == 2 and size <= 4096 and size % 512 != 0
        hs_packets.append(ctypes.string_at(address, size))
        return size
    direction, request, value, index, size, _, address = struct.unpack("@BBHHHIP", setup)
    if direction == 0x40:
        hs_packets.append((request, value, index, ctypes.string_at(address, size)))
    else:
        if request == 0x60 and index == 1:
            result = struct.pack("<I", 4080)
        else:
            result = struct.pack("<4s9I", b"BPR1", *next(hs_reports))
        assert len(result) == size
        ctypes.memmove(address, result, size)
    return size


with patch("fcntl.ioctl", side_effect=hs_ram_packet), contextlib.redirect_stdout(io.StringIO()):
    hs_reports = iter([hs_start, hs_done])
    reader["put"](None, hs_base, hs_data)
assert len(hs_packets) == 5
assert hs_packets[1] == struct.pack("<HH", 0x8000, 9) + hs_data[:4080]
assert hs_packets[2] == struct.pack("<HH", 0x8000 | 68, 9) + hs_data[4080:4080 + 480]
assert hs_packets[3] == struct.pack("<HH", 0x8000 | 76, 9) + hs_data[4080 + 480:]
assert hs_packets[4] == (0x63, 9, 0, b"")


def battery_packet(fd, request, value, index, size):
    if request == 0x51:
        return struct.pack("<4s7I", b"BPOD", 1, 0, 0, 0, 0, 0, 0)
    assert (request, value, index, size) == (0x65, 0x4250, 0, 20)
    return struct.pack("<5I", *next(samples))


battery = reader["battery"]
samples = iter([(1, 1, 4000, 74, 1), (1, 3, 4001, 74, 2), (3, 1, 0, 0, 3),
                (0x40402, 0, 0, 0, 4), (1, 0, 4000, 101, 5)])
output = io.StringIO()
with patch.dict(battery.__globals__, control=battery_packet), contextlib.redirect_stdout(output):
    battery(None)
    battery(None)
    assert "74% estimated  4000 mV  USB power, not charging" in output.getvalue()
    assert "4001 mV  USB power, charging" in output.getvalue()
    for message in ("ADC timeout", "I2C repeated start, phase 4", "Invalid BloodPod battery report"):
        try:
            battery(None)
        except SystemExit as exc:
            assert message in str(exc)
        else:
            raise AssertionError("Printed invalid battery data")


def idle_packet(fd, request, value, index, size):
    if request == 0x51:
        return struct.pack("<4s7I", b"BPOD", 1, 0, 0, 0, 0, 0, 0)
    assert (request, value, index, size) == (0x67, 0x4250, 0, 60)
    return struct.pack("<15I", *next(idle_samples))


# Time, wait time and counts can all wrap independently between samples.
sample = reader["IdleSample"](0xfffffff0, 1, 0xffffffff, 0xffffffff, 0xfffffff0,
                              0x1000, 0, 0, 0, 0, 0, 8000, 5, 0xffffffff, 0)
idle_samples = iter((sample, sample._replace(time_us=999984, wait_us=989984,
                                           interrupts=124, waits=124, divided=124),
                     sample._replace(fault=2)))
output = io.StringIO()
idle = reader["idle"]
with patch.dict(idle.__globals__, control=idle_packet), patch("time.sleep"), contextlib.redirect_stdout(output):
    idle(None, 1)
    assert "125.0 IRQ/s  125 waits  125 divided  wait + settle 99.00%" in output.getvalue()
    try:
        idle(None, 1)
    except SystemExit as exc:
        assert "Clock readback failed" in str(exc)
    else:
        raise AssertionError("Ignored an idle clock fault")


def display_packet(fd, request, value, index, size):
    if request == 0x51:
        return struct.pack("<4s7I", b"BPOD", 1, 0, 0, 0, 0, 0, 0)
    if request == 0x68 and index == 1:
        assert (value, size) == (0x4250, 32)
        return struct.pack("<8I", 6, 0, 2, 0x20086, 0, 0x01e00140, 0x1b380002, 0x103)
    if request == 0x68:
        assert (value, index, size) == (0x4250, 0, 40)
        return struct.pack("<10I", *next(displays))
    assert (request, value, size) == (0x69, 0x4250, 4) and index < 3
    return struct.pack("<I", next(timings) + index)


start = reader["DisplaySample"](0xfffffff1, 200, 8000, 7800, 200, 0xfffffff0, 9200, 1, 0, 0xfffffff0)
displays = iter((start, start._replace(paints=45, flips=44, time_us=999984), start._replace(bank=2)))
timings = iter([600, 400, 100, 200, 800] * 3)
display = reader["display"]
output = io.StringIO()
with patch.dict(display.__globals__, control=display_packet), patch("time.sleep"), contextlib.redirect_stdout(output):
    display(None, 1, True)
    assert "60.0 paints/s  60.0 flips/s" in output.getvalue()
    assert "Panel asleep  sleeps 2  fault 00  CLCD 00020086  scan 00000000" in output.getvalue()
    assert "320x480 copy  401 us median" in output.getvalue() and "64x64 fill  402 us" in output.getvalue()
    try:
        display(None, None, False)
    except SystemExit as exc:
        assert "Invalid BloodPod display" in str(exc)
    else:
        raise AssertionError("Printed an invalid display page")


# The listening test is a single faded low sine. The silent path sends
# only zeroes and explicitly keeps the amplifier disabled.
tone = reader["test_pcm"](False)
silent = reader["test_pcm"](True)
assert tone != silent == bytes(19200 * 4)
samples = [left for left, right in struct.iter_unpack("<hh", tone) if left == right]
assert len(samples) == 64800 and samples[0] == samples[-1] == 0
assert max(map(abs, samples)) == 16384
assert max(abs(a - b) for a, b in zip(samples, samples[1:])) <= 1607
assert samples[12000:12064] == samples[12064:12128]


def audio_packet(fd, request, value, index, size):
    if request == 0x51:
        return struct.pack("<4s7I", b"BPOD", 1, 0, 0, 0, 0, 0, 0)
    if request == 0x6a:
        assert (value, index, size) == (42, mode, 0)
        return b""
    if request == 0x6b and index == 1:
        assert (value, size) == (0x4250, 32)
        return struct.pack("<8I", 7, 3, 0, 0, 88, 0, 4, 42)
    assert (request, value, index, size) == (0x6b, 0x4250, 0, 32)
    return struct.pack("<8I", *next(audio_states))


mode = 0x534c
audio_states = iter([(0,) * 8, (10, 0, 42, 0, 0x69, 19200, 1000, 0), (0, 1, 42, 0, 0x69, 19200, 800000, 0)])
bank = reader["Transfer"](262144, 42, len(silent), zlib.crc32(silent), 0, 0, 0, 0, 0)
play = reader["audio"]
output = io.StringIO()
with patch.dict(play.__globals__, control=audio_packet, transfer_info=lambda fd: bank,
                put=lambda fd, info, data: None), patch("time.sleep"), contextlib.redirect_stdout(output):
    play(None, arguments(["play", "--silent"]))
    assert "complete  silent" in output.getvalue()

    mode = 0x5441
    bank = bank._replace(length=len(tone), crc=zlib.crc32(tone))
    audio_states = iter([(0,) * 8, (0, 0, 42, 1, 0, 0, 0, 0)])
    play(None, arguments(["play", "--tone"]))
    assert "tap PLAY SOUND" in output.getvalue()

    audio_states = iter([(10, 0, 0xffffffff, 0, 0x69, 512, 1_234_567, 0)])
    play(None, arguments(["audio"]))
    assert "phase 10  stream-silent  codec 69  512 frames" in output.getvalue()


def storage_packet(fd, request, value, index, size):
    if request == 0x51:
        return struct.pack("<4s7I", b"BPOD", 1, 0, 0, 0, 0, 0, 0)
    assert (request, value, index, size) == (0x6c, 0x4250, 0x4944, 32)
    return struct.pack("<4I8s8s", result, 1, 0x220, gates, ident, other)


storage = reader["storage"]
output = io.StringIO()
with patch.dict(storage.__globals__, control=storage_packet), contextlib.redirect_stdout(output):
    other = b"\xff" * 8
    result, gates, ident = 0, 0x220, bytes.fromhex("ec 01 02 03 04 05 06 07")
    storage(None)
    assert "CE0  ec 01 02 03 04 05 06 07  Samsung" in output.getvalue()
    assert "CE1  ff ff ff ff ff ff ff ff  no valid ID" in output.getvalue()
    for result, gates, ident, message in [(7, 0x220, ident, "reset timeout"), (0, 0, ident, "gates changed"),
                                          (0, 0x220, bytes(8), "Neither chip")]:
        try:
            storage(None)
        except SystemExit as exc:
            assert message in str(exc)
        else:
            raise AssertionError("Accepted an invalid NAND probe")

    assert "Unrecognized geometry" in output.getvalue()
    result, gates = 0, 0x220
    ident = bytes.fromhex("89 d7 d5 3e 78")
    other = ident + b"xyz"
    storage(None)
    assert "8 GiB raw" in output.getvalue() and "4,096 data + 218 spare" in output.getvalue()
    other = bytes.fromhex("89 d7 d5 3e 74")
    storage(None)
    assert output.getvalue().count("8 GiB raw") == 1


def page_packet(fd, request, value, index, size):
    if request == 0x51:
        return struct.pack("<4s7I", b"BPOD", 1, 0, 0, 0, 0, 0, 0)
    assert (request, value, index, size) == (0x6d, 0xffff, 0x4e1f, 64)
    tail = (42, 43, 1, 0x43313134, 0x43, 0, 0, 0, 0) if not result else (0,) * 9
    return struct.pack("<16I", result, 1, 0x220, 0x220, 1048575, a, b, *tail)


page = reader["nand_page"]
output = io.StringIO()
with patch.dict(page.__globals__, control=page_packet), contextlib.redirect_stdout(output):
    result, a, b = 0, 1, 5
    page(None, 1, 1048575)
    assert "ECC max 0/2" in output.getvalue() and "411C VSVFL" in output.getvalue()
    result, a, b = 21, 0x20000000, 0x20000000
    page(None, 1, 1048575)
    assert "blank on both reads" in output.getvalue()
    for result, a, b in [(19, 0x40000001, 0x40000001),
                         (20, 0x10000000, 0x10000000), (22, 0, 0), (0, 0, 0x10000000), (21, 0, 0)]:
        try:
            page(None, 1, 1048575)
        except SystemExit:
            pass
        else:
            raise AssertionError("Accepted a failed or inconsistent NAND read")

try:
    runpy.run_path("tools/touch_fit.py")["read_program"](bytes(4184))
except SystemExit as exc:
    assert "Unexpected N72 NAND read program" in str(exc)
else:
    raise AssertionError("Accepted an unknown NAND program")


def partition_packet(fd, request, value, index, size):
    if request == 0x51:
        return struct.pack("<4s7I", b"BPOD", 1, 0, 0, 0, 0, 0, 0)
    assert (request, index, size) == (0x6e, 0x504d, 64)
    if value == 0:
        return struct.pack("<5I44x", 0, 0, 0x220, 0x220, cursor)
    assert value == 1
    return struct.pack("<16I", 0, 0, 0x220, 0x220, 0, 17, 18, 37, 20, 851052,
                       718362, 1964863, 6, 174080, data_start, 1790762)


partitions = reader["partitions"]
output = io.StringIO()
with patch.dict(partitions.__globals__, control=partition_packet), contextlib.redirect_stdout(output):
    cursor, data_start = 1, 174086
    partitions(None)
    assert "713,031,680 bytes" in output.getvalue() and "7,334,961,152 bytes" in output.getvalue()
    for cursor, data_start in [(2, 174086), (1, 174085)]:
        try:
            partitions(None)
        except SystemExit:
            pass
        else:
            raise AssertionError("Accepted a skipped scan step or overlapping partitions")


# A file can be replaced in the same slot while a host is reading it.
def ram_packet(fd, request, value, index, size):
    if request == 0x51:
        return struct.pack("<4s7I", b"BPOD", 1, 0, 0, 0, 0, 0, 0)
    if request == 0x70:
        assert (value, index, size) == (0, 0x4452, 64)
        return struct.pack("<4s6I20s4I", b"BPD1", next(versions), 1, 4096, 4096, 65,
                           zlib.crc32(sample), b"demo", 0, 0, 4096, 0)
    assert request == 0x71 and value == 0 and (index, size) in ((0, 64), (1, 1))
    return sample[index*64:index*64+size]


ram_files = reader["ram_files"]
sample = bytes(range(65))
download = argparse.Namespace(operation="get", name="demo", path="out")
saved = []
with patch.dict(ram_files.__globals__, control=ram_packet, write_output=lambda path, data: saved.append(data)):
    versions = iter([2, 3])
    try:
        ram_files(None, download)
    except SystemExit as exc:
        assert "RAM file changed" in str(exc)
    else:
        raise AssertionError("Accepted a replaced RAM file")
    assert not saved
    versions = iter([3, 3])
    ram_files(None, download)
    assert saved == [sample]

for invalid in ("", ".hidden", "../x", "a/b", "x"*21):
    try:
        reader["ram_name"](invalid)
    except argparse.ArgumentTypeError:
        pass
    else:
        raise AssertionError(f"Accepted an invalid RAM name {invalid!r}")


# Start without a device. Re-scan after a lost session rather than
# retrying the old usbfs address. A normal exit ends the watch.
main = reader["main"]
scan = Mock(side_effect=[None, Path("/dev/bus/usb/001/080"), None, Path("/dev/bus/usb/001/081")])
with patch.dict(main.__globals__, device=scan), patch("sys.argv", ["bloodpod.py", "deck"]), \
        patch("time.sleep"), patch("os.access", return_value=True), contextlib.redirect_stderr(io.StringIO()), \
        patch("subprocess.call", side_effect=[75, 0]) as runs:
    main()
    assert runs.call_count == 2 and scan.call_count == 4

# The host must not count a previous frame as success, even across ID
# reuse. A lost status stage is resolved by reading, never by relaunching.
image = struct.pack("<4s8I", b"BPA1", 1, 0x08012000, 36, 0x08012020, 320, 0, 0, 0xe12fff1e)
reader["check_app"](image)
reader["check_app"](image[:24] + b"CON1" + image[28:])
reader["check_app"](image[:24] + b"SYS1" + image[28:])
reader["check_app"](image[:24] + b"CPU1" + image[28:])
reader["check_app"](image[:24] + b"FLX2" + image[28:])


def sized_app(size, abi=2, words=16384):
    return struct.pack("<4s7I", b"BPA1", abi, 0x08012000, size, 0x08012020, words, 0, 0) + bytes(size - 32)


reader["check_app"](sized_app(262144))
for bad in (image[:32], image[:-1], b"XXXX" + image[4:], image + bytes(8192), image[:24] + b"CON2" + image[28:],
            sized_app(262148), sized_app(40, 1), sized_app(40, 2, 320), sized_app(40, 2, 16385)):
    try:
        reader["check_app"](bad)
        raise AssertionError("invalid app accepted")
    except SystemExit as exc:
        assert "BPA1" in str(exc)
launch = reader["launch_app"]
upload = Mock(published=22, crc=zlib.crc32(image))
for result, expected in ((2, None), (7, "previous image restored"), (10, "previous image restored"),
                         (12, "service request denied (code 12), previous image restored")):
    attempt = Mock(side_effect=TimeoutError())
    reports = [(0xffffffff, 22, upload.crc, 2), (0, 22, upload.crc, 1), (0, 22, upload.crc, result)]
    with patch.dict(launch.__globals__, status=Mock(), app_status=Mock(side_effect=reports),
                    transfer_info=Mock(), put=Mock(return_value=upload), control=attempt), contextlib.redirect_stdout(io.StringIO()):
        try:
            launch(None, image)
            assert expected is None
        except SystemExit as exc:
            assert expected and expected in str(exc)
        attempt.assert_called_once_with(None, 0x7a, 22, 0x4150, 0)

# Install packages are distinct from bundled replacements. Even a well-formed
# header cannot request privileged services or shadow a built-in tag.
install = struct.pack("<4s5I4sII12s11I", b"BPA2", 1, 0x08012000, 92, 0x08012020, 320,
                      b"INK1", 0x43, 0xe12fff1e, b"INK         ", *range(11))
reader["check_app"](install, True)
reader["check_app"](install[:28] + struct.pack("<I", 0x183) + install[32:], True)
reader["check_app"](install[:28] + struct.pack("<I", 0x301) + install[32:], True)
reader["check_app"](install[:28] + struct.pack("<I", 0x00040401) + install[32:], True)
for bad in (image, install[:24] + b"SYS1" + install[28:], install[:28] + bytes([33]) + install[29:],
            install[:28] + struct.pack("<I", 0x81) + install[32:],
            install[:28] + struct.pack("<I", 0x801) + install[32:],
            install[:28] + struct.pack("<I", 0x00040001) + install[32:],
            install[:36] + bytes(12) + install[48:], install[:-4] + struct.pack("<I", 2048)):
    try:
        reader["check_app"](bad, True)
        raise AssertionError("invalid installation accepted")
    except SystemExit as exc:
        assert "BPA2" in str(exc)

empty = struct.pack("<I20x", 6)
ink = struct.pack("<I4sI12s", 7, b"INK1", 0x43, b"INK         ")
last_stop = reader["last_app_stop"]
stops = Mock(side_effect=[BrokenPipeError(), bytes(16), struct.pack("<I4sII", 2, b"INK1", 8000, 13)])
with patch.dict(last_stop.__globals__, control=stops), contextlib.redirect_stdout(io.StringIO()) as out:
    last_stop(None)
    last_stop(None)
    assert not out.getvalue()
    last_stop(None)
    assert "INK1  8000us  time budget exhausted" in out.getvalue()
    assert stops.call_args.args == (None, 0x79, 0x4250, 1, 16)

report = reader["installed_apps"]
empty2 = struct.pack("<I20xI20x", 8, 9)
with patch.dict(report.__globals__, control=Mock(side_effect=[empty + ink, empty2])):
    slots = report(None)
    assert len(slots) == 4 and not slots[0].label and slots[1].label == "INK"
    assert not slots[0].grants and slots[1].grants == 0x43
with patch.dict(report.__globals__, control=Mock(side_effect=[struct.pack("<3I", 0, 0, 0x70), empty + ink, empty2])):
    assert reader["input_state"](None) == (0, 0, "INK")
attempt = Mock(side_effect=[empty + ink, empty2, TimeoutError(), empty + struct.pack("<I20x", 7), empty2])
with patch.dict(report.__globals__, status=Mock(), control=attempt), contextlib.redirect_stdout(io.StringIO()):
    reader["remove_app"](None, "INK1")
    assert attempt.call_args_list[2].args == (None, 0x7c, 0x4e49, 0x314b, 0)

# A motion query must not initiate a sensor transaction or unsigned-wrap Z.
motion = reader["motion"]
snapshot = struct.pack("<7I", 1, 5, 0x073b, 123, 0x80c802ff, 9, 0)
with patch.dict(motion.__globals__, status=Mock(), control=Mock(return_value=snapshot)) as scope:
    with contextlib.redirect_stdout(io.StringIO()) as out:
        motion(None)
    scope["control"].assert_called_once_with(None, 0x7d, 0x4250, 0, 28)
    assert "X -18  Y -36  Z +1008 mg" in out.getvalue()

# An otherwise valid identification must not hide a failed clock restore.
gpu = reader["gpu"]
for after, done, error in ((0x1ff, 0x400, None), (0x11f, 0x400, "restore failed"), (0x1ff, 0, "Invalid MBX")):
    reply = struct.pack("<11I", 0, 0x1ff, 0x11f, after, 0xff, 0xffff, 0x12345678, 42, 0, done, 0)
    with patch.dict(gpu.__globals__, status=Mock(), control=Mock(return_value=reply)) as scope:
        with contextlib.redirect_stdout(io.StringIO()) as out:
            try:
                gpu(None)
            except SystemExit as exc:
                assert error and error in str(exc)
            else:
                assert error is None and "revision 12345678" in out.getvalue()
        scope["control"].assert_called_once_with(None, 0x7e, 0x4250, 0, 44)

# A complete 3D event with a bad count, stuck acknowledgement or invalid
# capture must never be published, even when the kernel reports success.
triangle = [0, 0x1ff, 0x11f, 0x1ff, 0xff, 0xffff, 0, 42, 0x4c, 0xff4258, 0x0a0a0a, 0, 9, 4096, 1152, 0]
for field, value in ((8, 0x40), (11, 1), (12, 0), (13, 4097), (14, 1151), (15, 4), (0, 0)):
    report = triangle.copy()
    report[field] = value
    usb = Mock(return_value=struct.pack("<16I", *report))
    with patch.dict(gpu.__globals__, status=Mock(), control=usb, capture_png=Mock(return_value=b"PNG"),
                    write_output=Mock()) as scope, contextlib.redirect_stdout(io.StringIO()):
        try:
            gpu(None, "output.png")
        except SystemExit as exc:
            assert field != 0 and "Invalid MBX" in str(exc)
            scope["write_output"].assert_not_called()
        else:
            assert field == 0
            scope["capture_png"].assert_called_once_with(None, 64, 64, 9, 4096)
            scope["write_output"].assert_called_once_with("output.png", b"PNG")
        usb.assert_called_once_with(None, 0x7e, 0x4250, 1, 64)

# One request per sample. Timings from a bad gate, event, or image must
# not enter the median. Saturated tint channels have their own result.
def bench_reply(index, cpu):
    done = 0x400 if 6 <= index <= 9 else 0x4c
    rounded = index >= 10
    return [17 if rounded else 0, 0x1ff, 0x11f, 0x1ff, 0xff, 0xffff, 0, 190,
            0, done, 0, cpu, 31, 0xef9fad, 0xf09fad, 3 if rounded else 0]


bench = reader["gpu_bench"]
samples = [struct.pack("<16I", *bench_reply(i, t)) for i in range(2, 13) for t in (1, 43, 999, 40, 2)]
with patch.dict(bench.__globals__, status=Mock(), control=Mock(side_effect=samples)) as scope:
    with contextlib.redirect_stdout(io.StringIO()) as out:
        bench(None)
    assert [c.args for c in scope["control"].call_args_list] == [
        (None, 0x7e, 0x4250, i, 64) for i in range(2, 13) for _ in range(5)]
    rows = out.getvalue().splitlines()[2:]
    assert rows[4].split() == ["Sprite", "16x16", "40", "31", "190", "exact"]
    assert rows[-1].split() == ["Tint", "64x64", "40", "31", "190", "3", "rounded"]

for sample, field, value in ((6, 3, 0), (6, 9, 0x4c), (6, 15, 1), (6, 0, 17),
                             (10, 9, 0x24c), (10, 12, 191), (10, 0, 16), (10, 15, 0)):
    report = bench_reply(sample, 42)
    report[field] = value
    with patch.dict(bench.__globals__, control=Mock(return_value=struct.pack("<16I", *report))):
        try:
            reader["gpu_report"](None, sample)
        except SystemExit as exc:
            assert "MBX" in str(exc)
        else:
            raise AssertionError("Bad GPU benchmark report accepted")
