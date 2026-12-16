#!/usr/bin/env python3
"""
Build a boot.img for the Samsung Galaxy Tab E SM-T560 (gtelwifi, SC7730).

Format (from the LineageOS device tree, device/samsung/gtelwifi):
  - Android boot image header v0, page size 2048, base 0x00000000,
    ramdisk offset 0x01000000, second offset 0x00f00000, tags 0x100,
    board name "sc8830"
  - CAF-style "dt_size" field in the header, followed by a dt.img
  - dt.img = QCDT v1 layout with magic "SPRD", entries matched on
    "sprd,sc-id = <8830 REV 0x20000>" (dtbToolSPRD)

We do not know the hardware revision of the user's board, so the same
mainline DTB is emitted once per known revision with its own sc-id.

The DEXP C18 (Unisoc SC7731E, Android 11) uses a different format
(--format c18): an Android boot image header v2 whose DTB section is an
Android "dt_table" (big-endian, magic 0xd7b7ab1e) wrapping one FDT - the
same container the stock boot_a and the dtbo partition use (the stock
dtb partition is empty), with the stock addresses: kernel 0x8000,
ramdisk 0x05400000, tags 0, dtb 0x1f00000. The kernel payload is the raw
uncompressed ARM "Image" (the stock image carries no zImage magic at
offset 0x24). No SPRD dt.img is produced.
"""
import argparse
import gzip
import hashlib
import io
import os
import struct
import subprocess
import tempfile

PAGE = 2048
BASE = 0x00000000
KERNEL_OFFSET = 0x00008000
RAMDISK_OFFSET = 0x01000000
SECOND_OFFSET = 0x00F00000
TAGS_OFFSET = 0x00000100
# Stock KERNEL and the TWRP image in RECOVERY both leave the board name empty
BOARD = b""
CHIPSET = 8830
SOC_REV = 0x20000
BOARD_REVS = [2, 3, 4, 5, 6, 9, 10, 11]   # all gtelwifi revisions in vendor tree


def pad_qcdt(n):
    """dtbToolSPRD always pads, even a full extra page if already aligned."""
    return PAGE - (n % PAGE)


def pad_align(n):
    return (PAGE - (n % PAGE)) % PAGE


def dtb_for_rev(dts_dtb, rev, tmp):
    """Decompile, patch sprd,sc-id, recompile."""
    src = subprocess.run(["dtc", "-q", "-I", "dtb", "-O", "dts", dts_dtb],
                         check=True, capture_output=True, text=True).stdout
    old = "sprd,sc-id = <0x227e 0x0b 0x20000>;"
    assert old in src, "sc-id property not found in DTB"
    src = src.replace(old, f"sprd,sc-id = <0x227e {rev:#04x} 0x20000>;")
    out = os.path.join(tmp, f"rev{rev}.dtb")
    subprocess.run(["dtc", "-q", "-I", "dts", "-O", "dtb", "-o", out, "-"],
                   input=src, check=True, text=True)
    return open(out, "rb").read()


def build_dtimg(dtbs):
    count = len(dtbs)
    first = 12 + 20 * count + 4
    first += pad_qcdt(first)
    table, blobs, off = b"", b"", first
    for rev, blob in dtbs:
        size = len(blob) + pad_qcdt(len(blob))
        table += struct.pack("<5I", CHIPSET, rev, SOC_REV, off, size)
        blobs += blob + b"\0" * (size - len(blob))
        off += size
    hdr = b"SPRD" + struct.pack("<2I", 1, count) + table + struct.pack("<I", 0)
    hdr += b"\0" * (first - len(hdr))
    return hdr + blobs


def tiny_ramdisk():
    """Minimal newc cpio (just the trailer) - some bootloaders dislike size 0."""
    def entry(name, mode=0, nlink=1):
        name = name.encode() + b"\0"
        h = b"070701" + b"".join(b"%08X" % v for v in (
            0, mode, 0, 0, nlink, 0, 0, 0, 0, 0, 0, len(name), 0))
        rec = h + name
        rec += b"\0" * ((4 - len(rec) % 4) % 4)
        return rec
    data = entry("TRAILER!!!")
    data += b"\0" * ((512 - len(data) % 512) % 512)
    buf = io.BytesIO()
    with gzip.GzipFile(fileobj=buf, mode="wb", mtime=0) as g:
        g.write(data)
    return buf.getvalue()


def build_bootimg(kernel, ramdisk, dt, cmdline=b""):
    sha = hashlib.sha1()
    for blob in (kernel, ramdisk, b""):
        sha.update(blob)
        sha.update(struct.pack("<I", len(blob)))
    sha.update(dt)
    sha.update(struct.pack("<I", len(dt)))
    ident = sha.digest() + b"\0" * 12

    hdr = struct.pack(
        "<8s10I16s512s32s1024s",
        b"ANDROID!",
        len(kernel), BASE + KERNEL_OFFSET,
        len(ramdisk), BASE + RAMDISK_OFFSET,
        0, BASE + SECOND_OFFSET,
        BASE + TAGS_OFFSET,
        PAGE,
        len(dt), 0,
        BOARD, cmdline[:511], ident, b"")
    img = hdr + b"\0" * pad_align(len(hdr))
    for blob in (kernel, ramdisk, dt):
        img += blob + b"\0" * pad_align(len(blob))
    return img


# DEXP C18: boot image header v2, DTB embedded, stock load addresses
C18_KERNEL_OFFSET = 0x00008000
C18_RAMDISK_OFFSET = 0x05400000
C18_TAGS_OFFSET = 0x00000000
C18_DTB_OFFSET = 0x01f00000
C18_HEADER_SIZE = 1660

# Android/LK "dt_table" container, as found in the stock C18 boot_a dtb
# section and the dtbo partition: a 32-byte big-endian header followed by
# 32-byte big-endian entries, then the FDTs.
DT_TABLE_MAGIC = 0xD7B7AB1E
DT_TABLE_HEADER_SIZE = 0x20
DT_TABLE_ENTRY_SIZE = 0x20
DT_TABLE_PAGE_SIZE = 0x800


def wrap_dt_table(fdt, fdt_id=0, fdt_rev=0):
    """Wrap a raw FDT (dtb) in the Android dt_table the C18 bootloader wants."""
    entries_off = DT_TABLE_HEADER_SIZE
    dt_offset = DT_TABLE_HEADER_SIZE + DT_TABLE_ENTRY_SIZE
    total = dt_offset + len(fdt)
    hdr = struct.pack(
        ">8I",
        DT_TABLE_MAGIC, total, DT_TABLE_HEADER_SIZE, DT_TABLE_ENTRY_SIZE,
        1, entries_off, DT_TABLE_PAGE_SIZE, 0)
    entry = struct.pack(
        ">8I", len(fdt), dt_offset, fdt_id, fdt_rev, 0, 0, 0, 0)
    return hdr + entry + fdt


def build_bootimg_v2(kernel, ramdisk, dtb, cmdline=b""):
    """Android boot image header v2 (v0 + recovery_dtbo + dtb fields)."""
    sha = hashlib.sha1()
    # second and recovery_dtbo are empty, but are part of the hash
    for blob in (kernel, ramdisk, b"", b"", dtb):
        sha.update(blob)
        sha.update(struct.pack("<I", len(blob)))
    ident = sha.digest() + b"\0" * 12

    hdr_v0 = struct.pack(
        "<8s10I16s512s32s1024s",
        b"ANDROID!",
        len(kernel), C18_KERNEL_OFFSET,
        len(ramdisk), C18_RAMDISK_OFFSET,
        0, 0,                          # second
        C18_TAGS_OFFSET,
        PAGE,
        2,                             # header_version
        0,                             # os_version
        BOARD, cmdline[:511], ident, b"")
    assert len(hdr_v0) == 1632, len(hdr_v0)

    hdr_v1v2 = (struct.pack("<I", 0) +            # recovery_dtbo_size
                struct.pack("<Q", 0) +            # recovery_dtbo_offset
                struct.pack("<I", C18_HEADER_SIZE) +
                struct.pack("<I", len(dtb)) +     # dtb_size
                struct.pack("<Q", C18_DTB_OFFSET))

    hdr = hdr_v0 + hdr_v1v2
    assert len(hdr) == C18_HEADER_SIZE, len(hdr)

    img = hdr + b"\0" * pad_align(len(hdr))
    for blob in (kernel, ramdisk, dtb):
        img += blob + b"\0" * pad_align(len(blob))
    return img


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--zimage", help="compressed kernel (gtelwifi)")
    ap.add_argument("--image", help="raw ARM Image kernel (c18)")
    ap.add_argument("--ramdisk", help="ramdisk (cpio/gzip) for --format c18; "
                                      "default is the tiny empty cpio trailer")
    ap.add_argument("--dtb", required=True)
    ap.add_argument("--format", choices=["gtelwifi", "c18"], default="gtelwifi")
    ap.add_argument("--cmdline", default="")
    ap.add_argument("-o", "--out", required=True)
    a = ap.parse_args()

    if a.format == "c18":
        if not a.image:
            ap.error("--format c18 needs --image (the raw ARM Image)")
        kernel = open(a.image, "rb").read()
        fdt = open(a.dtb, "rb").read()
        dtb = wrap_dt_table(fdt)
        ramdisk = open(a.ramdisk, "rb").read() if a.ramdisk else tiny_ramdisk()
        img = build_bootimg_v2(kernel, ramdisk, dtb,
                              a.cmdline.encode())
        with open(a.out, "wb") as f:
            f.write(img)
        print(f"{a.out}: {len(img)} bytes, header v2, raw Image "
              f"{len(kernel)} bytes, ramdisk {len(ramdisk)} bytes, "
              f"dt_table {len(dtb)} bytes (FDT {len(fdt)}) at {C18_DTB_OFFSET:#x}")
        return

    if not a.zimage:
        ap.error("--format gtelwifi needs --zimage")
    kernel = open(a.zimage, "rb").read()

    with tempfile.TemporaryDirectory() as tmp:
        dtbs = [(r, dtb_for_rev(a.dtb, r, tmp)) for r in BOARD_REVS]
    dt = build_dtimg(dtbs)
    # No SEANDROIDENFORCE trailer: stock carries an RSA signature block
    # instead, and the unsigned TWRP image that sboot boots carries nothing.
    img = build_bootimg(kernel, tiny_ramdisk(), dt)
    with open(a.out, "wb") as f:
        f.write(img)
    with open(os.path.splitext(a.out)[0] + "-dt.img", "wb") as f:
        f.write(dt)
    print(f"{a.out}: {len(img)} bytes, dt.img {len(dt)} bytes, "
          f"{len(dtbs)} board revisions")


if __name__ == "__main__":
    main()
