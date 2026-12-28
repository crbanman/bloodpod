# EP2 receives up to 8 high-speed packets (4 KiB DMA burst) into its private
# uncached window. Simulate completion alongside the next EP0 request.
set $bulk = (unsigned int)&usb_bulk_rx
define bulk_ready
    if *(unsigned int*)($usbbase + 0xb54) != $bulk || *(unsigned int*)($usbbase + 0xb50) != 0x401000 || (*(unsigned int*)($usbbase + 0xb40) & 0xefffffff) != 0x84088200
        echo Wrong bulk OUT window\n
        quit 1
    end
    set {unsigned int}($usbbase + 0xb50) = 4096 - $arg0
    set {unsigned int}($usbbase + 0xb48) = 1
    set {unsigned int}($usbbase + 0x818) = 0x40000
end
define bulk_only
    set {unsigned int}($usbbase + 0x14) = 0x80000
    set {unsigned int}($usbbase + 0xb08) = 0
    check_frame
    set {unsigned int}($usbbase + 0x818) = 0
end

# Stage 60 of 65 zero bytes, then disconnect before the tail.
set {unsigned int}$bulk = 0x4250
set {unsigned int}($bulk + 4) = 65
set {unsigned int}($bulk + 8) = 0x1dcdf777
bulk_ready 12
bulk_only
set {unsigned int}$bulk = 0x10000
set {unsigned int}($bulk + 4) = 0
set {unsigned int}($bulk + 8) = 0
bulk_ready 64
bulk_only
usb_reset
if *(unsigned int*)($usbbase + 0xb40) & 0x80000000
    echo Bulk OUT remained enabled on reset\n
    quit 1
end
setup 0x00010900 0 0
ack
check_frame

# A short tail must leave the prefix intact.
set {unsigned int}$bulk = 0x10001
bulk_ready 8
setup 0x425060c0 0x280000 40
set {unsigned int}($usbbase + 0x818) = 0
set $report = (unsigned int*)$tx
if $report[0] != 0x31525042 || $report[1] != 262144 || $report[2] || $report[5] != 1 || $report[8] != 60 || $report[9] != 0x04128908
    echo Unexpected upload progress after USB reset\n
    quit 1
end
ack
check_frame
bulk_ready 9
setup 0x16340 0 0
set {unsigned int}($usbbase + 0x818) = 0
ack
check_frame
setup 0x164c0 0x10001 1
if *(unsigned char*)$tx != 0
    echo Wrong published tail byte\n
    quit 1
end
ack
check_frame

# A separate bulk command stores the verified publication as "test".
# Force the directory acknowledgement to arrive alongside EP2 completion.
set $cmd = (unsigned int*)$bulk
set $cmd[0] = 0x3144fff0
set $cmd[1] = 42
set $cmd[2] = 0
set $cmd[3] = 2
set $cmd[4] = 1
set $cmd[5] = 0x1dcdf777
set $cmd[6] = 0x74736574
bulk_ready 64
setup 0x70c0 0x404452 64
set {unsigned int}($usbbase + 0x818) = 0
if $report[0] != 0x31445042 || !$report[1] || $report[4] != 4096 || $report[5] != 65 || $report[6] != 0x1dcdf777 || $report[7] != 0x74736574 || $report[12] != 42 || $report[13] != 0
    echo RAM disk did not store the published bank\n
    quit 1
end
ack
check_frame
setup 0x71c0 0x10001 1
if *(unsigned char*)$tx != 0
    echo Wrong RAM file tail byte\n
    quit 1
end
ack
check_frame

# Verify High-Speed 4080-byte burst capability advertisement and DMA burst upload.
setup 0x425060c0 0x040001 4
if *(unsigned int*)$tx != 4080
    echo Expected 4080-byte high-speed bulk burst size\n
    quit 1
end
ack
check_frame
python
import zlib, struct
ram = gdb.selected_inferior()
bulk = int(gdb.parse_and_eval("(unsigned int)&usb_bulk_rx"))
payload = bytes((i * 73 + 19) & 255 for i in range(4100))
crc = zlib.crc32(payload)
ram.write_memory(bulk, struct.pack("<3I", 0x4250, len(payload), crc))
gdb.execute(f"set $burst_crc = {crc}")
end
bulk_ready 12
bulk_only
python
ram.write_memory(bulk, struct.pack("<HH", 0x8000, 2) + payload[:4080])
end
bulk_ready 4084
bulk_only
python
ram.write_memory(bulk, struct.pack("<HH", 0x8000 | 68, 2) + payload[4080:])
end
bulk_ready 24
setup 0x26340 0 0
set {unsigned int}($usbbase + 0x818) = 0
ack
check_frame
setup 0x425060c0 0x280000 40
if $report[2] != 2 || $report[3] != 4100 || $report[4] != $burst_crc
    echo High-speed burst upload did not commit\n
    quit 1
end
ack
check_frame

# Verify High-Speed 4 KiB bulk IN staging (EP1 IN) for the published RAM bank.
set $bulkin = (unsigned int)&usb_bulk_tx
setup 0x00026140 0x8000 0
if *(unsigned int*)($usbbase + 0x934) != $bulkin || *(unsigned int*)($usbbase + 0x930) != ((8 << 19) | 4096) || *(unsigned int*)($usbbase + 0x920) != 0x84488200
    echo Bulk IN chunk 0 did not arm EP1 IN DMA cleanly\n
    quit 1
end
if *(unsigned int*)$bulkin != (19 | (92 << 8) | (165 << 16) | (238 << 24))
    echo Bulk IN chunk 0 payload mismatch\n
    quit 1
end
ack
# Simulate EP1 IN DMA completion clearing DIEPINT1 and EPENA.
set {unsigned int}($usbbase + 0x920) = 0x04488200
set {unsigned int}($usbbase + 0x928) = 1
set {unsigned int}($usbbase + 0x818) = 2
set {unsigned int}($usbbase + 0x14) = 0x40000
check_frame
set {unsigned int}($usbbase + 0x818) = 0
setup 0x00026140 0x8001 0
if *(unsigned int*)($usbbase + 0x930) != ((1 << 19) | 4)
    echo Bulk IN tail chunk armed wrong length\n
    quit 1
end
set {unsigned int}($usbbase + 0x920) = 0x04488200
ack
check_frame
