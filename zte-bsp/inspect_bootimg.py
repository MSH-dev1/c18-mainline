#!/usr/bin/env python3
"""Inspect a C18 Android boot image header v2: sizes, load addresses, DT table
magic, AVB footer presence, and sha256. Read-only; used in CI and offline."""
import hashlib
import struct
import sys


def sha256(p):
    h = hashlib.sha256()
    with open(p, "rb") as f:
        for c in iter(lambda: f.read(1 << 20), b""):
            h.update(c)
    return h.hexdigest().upper()


def main():
    if len(sys.argv) != 2:
        sys.exit("usage: inspect_bootimg.py <boot.img>")
    p = sys.argv[1]
    b = open(p, "rb").read()
    magic = b[:8]
    (ksize, kaddr, rsize, raddr, ssize, saddr, tags, page,
     hv, osver) = struct.unpack("<10I", b[8:48])
    print("file        :", p)
    print("size        : %d bytes (%.2f MiB)" % (len(b), len(b) / 1048576.0))
    print("magic       :", magic)
    print("kernel_size : %d  load=%#x" % (ksize, kaddr))
    print("ramdisk_size: %d  load=%#x" % (rsize, raddr))
    print("second_size : %d  load=%#x" % (ssize, saddr))
    print("tags_addr   : %#x" % tags)
    print("page_size   :", page)
    print("header_ver  :", hv)
    print("os_version  : %#x" % osver)
    if hv >= 1:
        (recdtbo_size,) = struct.unpack("<I", b[1632:1636])
        (recdtbo_off,) = struct.unpack("<Q", b[1636:1644])
        (hdr_size,) = struct.unpack("<I", b[1644:1648])
        (dtb_size,) = struct.unpack("<I", b[1648:1652])
        (dtb_addr,) = struct.unpack("<Q", b[1652:1660])
        print("header_size :", hdr_size)
        print("dtb_size    : %d  load=%#x" % (dtb_size, dtb_addr))
        print("rec_dtbo    : size=%d off=%#x" % (recdtbo_size, recdtbo_off))
    # DT table wrapper (LK dt_table, big-endian magic 0xd7b7ab1e) after the header
    magic_be = struct.pack(">I", 0xD7B7AB1E)
    idx = b.find(magic_be, 1668)
    print("dt_table    :", ("found at %#x" % idx) if idx >= 0 else "NOT FOUND (plain FDT?)")
    # AVB footer: last 64 bytes carry "AVBf"
    if b[-64:][:4] == b"AVBf":
        (ver,) = struct.unpack(">I", b[-64+4:-64+8])
        (orig,) = struct.unpack(">Q", b[-64+12:-64+20])
        (psize,) = struct.unpack(">Q", b[-64+20:-64+28])
        print("avb footer  : present  version=%d original=%d partition_size=%d" % (ver, orig, psize))
    else:
        print("avb footer  : none")
    print("sha256      :", sha256(p))


if __name__ == "__main__":
    main()
