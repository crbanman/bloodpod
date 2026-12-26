"""Resolve the actual trap records from the just-booted ARM kernel."""
from pathlib import Path
import struct
import subprocess
import sys


def report(name):
    words = struct.unpack("<9I", Path(f"build/{name}.bin").read_bytes())
    key = f"{words[7]:08X}{words[8]:08X}"
    command = [sys.executable, "tools/panic.py", key, hex(words[1]), hex(words[5])]
    return subprocess.check_output(command, text=True)


assert "Site paint (entry check)" in report("assertion")
assert "Site console_layout (expression " in report("bounds")
