"""Resolve a photographed BloodPod panic using the matching local ELF."""
import argparse
import os
from pathlib import Path
import re
import subprocess
import sys


def build_id(elf):
    notes = subprocess.check_output(["readelf", "-n", elf], text=True, env={**os.environ, "LC_ALL": "C"})
    match = re.search(r"Build ID: ([0-9a-f]{16})\b", notes)
    if not match:
        sys.exit(f"Missing 64-bit build ID in {elf}")
    return match[1]


def resolve(elf, pc, site=None):
    # Ignore ARM's interleaved $a/$d mapping symbols. An inlined function
    # can own the Blood site even when the PC belongs to another function.
    listing = subprocess.check_output(["nm", "-n", elf], text=True)
    symbols = [(int(addr, 16), kind, name) for addr, kind, name in
               (line.split() for line in listing.splitlines()) if not name.startswith("$")]
    addresses = {name: addr for addr, _, name in symbols}
    if not addresses["_start"] <= pc < addresses["text_end"] or pc % 4:
        sys.exit("PC is outside the kernel or not ARM-aligned")
    start, _, name = next(s for s in reversed(symbols) if s[1] in "tT" and s[0] <= pc)
    name = name.removeprefix("blood$bloodpod_").split("$")[0]
    print(f"PC   {name} + 0x{pc - start:x}")
    if site is None:
        return
    label = next((name for addr, _, name in symbols if addr == site and name.startswith(".site_.fn_")), "")
    match = re.fullmatch(r"\.site_\.fn_([0-9a-f]{32})_(-?\d+)", label)
    if not match:
        sys.exit("Unknown Blood trap site for this build")
    # Blood 0.0.22 embeds the qualified name and first 12 hash digits.
    owner = re.search(rb"bloodpod:(\w+)#" + match[1][:12].encode() + rb"\x00", elf.read_bytes())
    if not owner:
        sys.exit("Missing Blood site owner")
    detail = "entry check" if match[2] == "-1" else f"expression {match[2]}"
    print(f"Site {owner[1].decode()} ({detail})")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("build", help="16 hex digits from the build row")
    parser.add_argument("pc", type=lambda value: int(value, 16))
    parser.add_argument("site", nargs="?", type=lambda value: int(value, 16))
    args = parser.parse_args()
    key = args.build.lower()
    if not re.fullmatch("[0-9a-f]{16}", key):
        parser.error("expected a 16-digit hexadecimal build ID")
    elf = Path("build/symbols") / f"{key}.elf"
    if not elf.exists():
        elf = Path("build/bloodpod.elf")
    if not elf.exists() or build_id(elf) != key:
        sys.exit(f"No matching ELF for build {key}")
    resolve(elf, args.pc, args.site)


if __name__ == "__main__":
    main()
