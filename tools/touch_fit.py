"""Build a private N72 touch image in a temporary directory outside the checkout."""
import hashlib
from pathlib import Path
import shutil
import struct
import subprocess
import sys

# N72 installer digest for the Z2F53,1 constructed firmware from iOS 4.2.1.
FW_SHA256 = "2dfe3d85449b79ce9eabdcae4e251156044229d4545975366c7810593159fd21"


def build(source, work):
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
    image = kernel[:-4] + struct.pack("<257I", len(fw), *cal) + fw
    if addr["_start"] + len(image) > addr["bss_start"]:
        sys.exit("Private payload would overlap BSS")
    (work / "bloodpod.bin").write_bytes(image)
    for name in ("bloodpod.its", "n72ap.dtb"):
        shutil.copy(Path("build") / name, work)
    subprocess.run(["mkimage", "-q", "-f", "bloodpod.its", "bloodpod.itb"], cwd=work, check=True)
    for index, original in enumerate((image, Path("build/board.dtb").read_bytes())):
        subprocess.run(["dumpimage", "-T", "flat_dt", "-p", str(index), "-o",
                        "extracted", "bloodpod.itb"], cwd=work, check=True, stdout=subprocess.DEVNULL)
        if (work / "extracted").read_bytes() != original:
            sys.exit("Private FIT verification failed")
    print("Verified N72 touch FIT with device calibration")


if __name__ == "__main__":
    build(Path(sys.argv[1]), Path(sys.argv[2]))
