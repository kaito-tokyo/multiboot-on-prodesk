#!/usr/bin/env python3
"""Turn a raw disk image into a fixed VHD in place by appending a VHD footer.

Hyper-V's Convert-VHD can then make a VHDX out of it (Gen2 VMs need VHDX).
"""
import struct
import sys
import time
import uuid


def chs(total_sectors: int):
    # Algorithm from the VHD specification (Appendix: CHS calculation).
    if total_sectors > 65535 * 16 * 255:
        total_sectors = 65535 * 16 * 255
    if total_sectors >= 65535 * 16 * 63:
        spt, heads = 255, 16
        cth = total_sectors // spt
    else:
        spt = 17
        cth = total_sectors // spt
        heads = (cth + 1023) // 1024
        if heads < 4:
            heads = 4
        if cth >= heads * 1024 or heads > 16:
            spt, heads = 31, 16
            cth = total_sectors // spt
        if cth >= heads * 1024:
            spt, heads = 63, 16
            cth = total_sectors // spt
    return cth // heads, heads, spt


def main(path: str) -> None:
    with open(path, "r+b") as f:
        f.seek(0, 2)
        size = f.tell()
        if size % 512:
            raise SystemExit("size is not a multiple of 512")
        f.seek(size - 512)
        if f.read(8) == b"conectix":
            raise SystemExit("already has a VHD footer")
        c, h, s = chs(size // 512)
        ts = int(time.time()) - 946684800  # seconds since 2000-01-01
        footer = bytearray(struct.pack(
            ">8sIIQI4sI4sQQHBBII16sB427s",
            b"conectix", 2, 0x00010000, 0xFFFFFFFFFFFFFFFF, ts,
            b"py  ", 0x00010000, b"Wi2k", size, size, c, h, s,
            2, 0, uuid.uuid4().bytes, 0, b"\0" * 427))
        checksum = (~sum(footer)) & 0xFFFFFFFF
        footer[64:68] = struct.pack(">I", checksum)
        f.seek(size)
        f.write(footer)


if __name__ == "__main__":
    main(sys.argv[1])
