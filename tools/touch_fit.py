"""Build a temporary N72 FIT with touch and optional NAND read firmware."""
import hashlib
from pathlib import Path
import shutil
import struct
import subprocess
import sys

# N72 installer digest for the Z2F53,1 constructed firmware from iOS 4.2.1.
FW_SHA256 = "2dfe3d85449b79ce9eabdcae4e251156044229d4545975366c7810593159fd21"


# N72 installer digest for iOS 4.2.1 program 0 only. In the private
# copy keep FMCTRL0.WPB low even when the sequencer selects a chip.
def read_program(blob):
    if hashlib.sha256(blob).hexdigest() != "bc2d7d8b5c017fc677c329ed01ffb910ac5b065ccd99b8e1686bf8e6b3a3047b":
        sys.exit("Unexpected N72 NAND read program")
    program = bytearray(blob)
    struct.pack_into("<I", program, 0x3c, 0x01000001)
    if hashlib.sha256(program).hexdigest() != "d7b426f5c89023d9796d861691af1ae51fc37573d7dfe64f0ba6e576be99860d":
        sys.exit("Unexpected write protection setting")
    return program


def build(source, work, fmss=None):
    root = Path.cwd().resolve()
    if any(path.resolve().is_relative_to(root) for path in (source, work)):
        sys.exit("Keep private touchscreen files outside the repository")
    fw = (source / "z2-n72.bin").read_bytes()
    cal = (source / "z2-n72-cal.bin").read_bytes()
    if len(fw) != 48612 or hashlib.sha256(fw).hexdigest() != FW_SHA256:
        sys.exit("Unexpected N72 touchscreen firmware")
    if len(cal) != 256 or len(set(cal)) == 1:
        sys.exit("Invalid N72 touchscreen calibration")
    kernel = Path("build/kernel.raw").read_bytes()
    symbols = subprocess.check_output(["nm", "build/bloodpod.elf"], text=True)
    addr = {line.split()[2]: int(line.split()[0], 16) for line in symbols.splitlines()
            if len(line.split()) == 3}
    if addr["touch_image"] + 4 != addr["_start"] + len(kernel) or kernel[-4:] != bytes(4):
        sys.exit("Missing touch image slot")
    if fmss:
        path = Path(fmss) / "read.seq"
        if path.resolve().is_relative_to(root):
            sys.exit("Keep NAND firmware outside the repository")
        program = read_program(path.read_bytes())
        offset = addr["nand_read_seq"] - addr["_start"]
        end = offset + len(program)
        if offset < 0 or end > len(kernel) - 4 or kernel[offset:end] != bytes(len(program)):
            sys.exit("Missing NAND read program slot")
        kernel = kernel[:offset] + program + kernel[end:]
    image = kernel[:-4] + struct.pack("<257I", len(fw), *cal) + fw
    if addr["_start"] + len(image) > addr["image_end"]:
        sys.exit("Private payload exceeds reserved image space")
    (work / "bloodpod.bin").write_bytes(image)
    for name in ("bloodpod.its", "n72ap.dtb"):
        shutil.copy(Path("build") / name, work)
    subprocess.run(["mkimage", "-q", "-f", "bloodpod.its", "bloodpod.itb"], cwd=work, check=True)
    for index, original in enumerate((image, Path("build/board.dtb").read_bytes())):
        subprocess.run(["dumpimage", "-T", "flat_dt", "-p", str(index), "-o",
                        "extracted", "bloodpod.itb"], cwd=work, check=True, stdout=subprocess.DEVNULL)
        if (work / "extracted").read_bytes() != original:
            sys.exit("Private FIT verification failed")
    print("Verified N72 private FIT with device calibration")


if __name__ == "__main__":
    build(Path(sys.argv[1]), Path(sys.argv[2]), sys.argv[3] if len(sys.argv) > 3 else None)
