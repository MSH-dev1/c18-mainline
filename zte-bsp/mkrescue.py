#!/usr/bin/env python3
"""Pack the C18 rescue boot image (ZTE-BSP kernel) with no external tools.

Inputs: the freshly built uncompressed ARM `Image`, the STOCK C18 base DTB
(unchanged hardware description), our rescue initramfs list + init, and a
static armhf busybox. Output: an Android boot image header v2 in exactly the
layout the C18 LK expects, with the DTB wrapped in the LK `dt_table` container
and an unsigned AVB hash footer, matching stock boot_a.

The only edit to the DTB is the /chosen/bootargs string (same length: loglevel
1 -> 7, add printk timestamps). Hardware nodes are left byte-identical.

Usage:
  mkrescue.py --image Image --dtb stock.dtb0 --list initramfs.list \
              --busybox /path/busybox --init init.sh --out c18-zte-rescue.img
"""
import argparse
import gzip
import hashlib
import os
import struct
import subprocess
import sys
import tempfile

PAGE = 2048
C18_KERNEL_OFFSET = 0x00008000
C18_RAMDISK_OFFSET = 0x05400000
C18_TAGS_OFFSET = 0x00000100
C18_DTB_OFFSET = 0x01f00000
C18_HEADER_SIZE = 1660
C18_OS_VERSION = 0x16000166

DT_TABLE_MAGIC = 0xD7B7AB1E
DT_TABLE_HEADER_SIZE = 0x20
DT_TABLE_ENTRY_SIZE = 0x20
DT_TABLE_PAGE_SIZE = 0x800

AVB_PARTITION_SIZE = 64 * 1024 * 1024
AVB_SALT = "0011223344556677889900112233445566778899001122334455667788990011"


def pad_align(n, a=PAGE):
    return (a - (n % a)) % a


# --- cpio (gen_init_cpio-style list, matches linux-c18/buildkit/mkcpio.py) ---
def cpio_hdr(name, mode, uid, gid, nlink, size, major=0, minor=0, rdevmajor=0, rdevminor=0):
    fields = [0, mode, uid, gid, nlink, 0, size, major, minor, rdevmajor, rdevminor,
              len(name) + 1, 0]
    out = b"070701" + b"".join(b"%08X" % v for v in fields)
    data = name.encode() + b"\0"
    data += b"\0" * ((4 - (110 + len(data)) % 4) % 4)
    return out + data


def build_cpio(listfile, out_gz):
    entries = []
    with open(listfile) as f:
        for line in f:
            line = line.strip()
            if not line or line.startswith("#"):
                continue
            entries.append(line.split())
    raw = bytearray()

    def emit(name, mode, uid, gid, nlink, data, **kw):
        raw.extend(cpio_hdr(name, mode, uid, gid, nlink, len(data), **kw))
        raw.extend(data)
        raw.extend(b"\0" * ((4 - len(data) % 4) % 4))

    for p in entries:
        kind = p[0]
        if kind == "dir":
            emit(p[1], int(p[2], 8) | 0o040000, int(p[3]), int(p[4]), 2, b"")
        elif kind == "file":
            with open(p[2], "rb") as fh:
                emit(p[1], int(p[3], 8) | 0o100000, int(p[4]), int(p[5]), 1, fh.read())
        elif kind == "nod":
            tb = 0o020000 if p[5] == "c" else 0o060000
            emit(p[1], int(p[2], 8) | tb, int(p[3]), int(p[4]), 1, b"",
                 major=int(p[6]), minor=int(p[7]))
        elif kind == "slink":
            emit(p[1], int(p[3], 8) | 0o120000, int(p[4]), int(p[5]), 1, p[2].encode())
        else:
            sys.exit("unknown list entry: " + line)
    emit("TRAILER!!!", 0, 0, 0, 1, b"")
    with open(out_gz, "wb") as f, gzip.GzipFile(fileobj=f, mode="wb", mtime=0) as g:
        g.write(bytes(raw))
    return len(raw)


# --- DTB bootargs patch (length-preserving) ---------------------------------
def patch_bootargs(dtb):
    swaps = [(b"loglevel=1", b"loglevel=7"),
             (b"printk.devkmsg=on", b"printk.time=1    ")]
    for old, new in swaps:
        assert len(old) == len(new)
        if old in dtb:
            dtb = dtb.replace(old, new)
            print("dtb bootargs: %s -> %s" % (old.decode(), new.decode()))
        else:
            print("dtb bootargs: pattern not found (skipped):", old.decode())
    return dtb


def wrap_dt_table(fdt, fdt_id=0, fdt_rev=0):
    entries_off = DT_TABLE_HEADER_SIZE
    dt_offset = DT_TABLE_HEADER_SIZE + DT_TABLE_ENTRY_SIZE
    total = dt_offset + len(fdt)
    hdr = struct.pack(">8I", DT_TABLE_MAGIC, total, DT_TABLE_HEADER_SIZE,
                      DT_TABLE_ENTRY_SIZE, 1, entries_off, DT_TABLE_PAGE_SIZE, 0)
    entry = struct.pack(">8I", len(fdt), dt_offset, fdt_id, fdt_rev, 0, 0, 0, 0)
    return hdr + entry + fdt


def build_bootimg_v2(kernel, ramdisk, dtb, cmdline=b""):
    sha = hashlib.sha1()
    for blob in (kernel, ramdisk, b"", b"", dtb):
        sha.update(blob)
        sha.update(struct.pack("<I", len(blob)))
    ident = sha.digest() + b"\0" * 12
    hdr_v0 = struct.pack(
        "<8s10I16s512s32s1024s", b"ANDROID!",
        len(kernel), C18_KERNEL_OFFSET,
        len(ramdisk), C18_RAMDISK_OFFSET,
        0, 0,
        C18_TAGS_OFFSET, PAGE, 2, C18_OS_VERSION,
        b"", cmdline[:511], ident, b"")
    hdr_v1v2 = (struct.pack("<I", 0) + struct.pack("<Q", 0) +
                struct.pack("<I", C18_HEADER_SIZE) +
                struct.pack("<I", len(dtb)) + struct.pack("<Q", C18_DTB_OFFSET))
    hdr = hdr_v0 + hdr_v1v2
    assert len(hdr) == C18_HEADER_SIZE
    img = hdr + b"\0" * pad_align(len(hdr))
    for blob in (kernel, ramdisk, dtb):
        img += blob + b"\0" * pad_align(len(blob))
    return img


def sha256_file(path):
    h = hashlib.sha256()
    with open(path, "rb") as f:
        for c in iter(lambda: f.read(1 << 20), b""):
            h.update(c)
    return h.hexdigest().upper()


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--image", required=True)
    ap.add_argument("--dtb", required=True)
    ap.add_argument("--list", required=True)
    ap.add_argument("--busybox", required=True)
    ap.add_argument("--init", required=True)
    ap.add_argument("--dropbear", help="static dropbear binary (optional)")
    ap.add_argument("--dropbearkey", help="static dropbearkey binary (optional)")
    ap.add_argument("--authorized-keys", dest="authorized_keys",
                    help="SSH authorized_keys file (optional)")
    ap.add_argument("--cmdline", default="console=ttyS1,115200n8 loglevel=7 printk.time=1")
    ap.add_argument("--ramdisk-out", dest="ramdisk_out",
                    help="also write the gzipped initramfs (cpio.gz) to this path")
    ap.add_argument("--out", required=True)
    ap.add_argument("--no-avb", action="store_true")
    a = ap.parse_args()

    here = os.path.dirname(os.path.abspath(a.list))
    tmp = tempfile.mkdtemp(prefix="c18rescue-")
    local = os.path.join(tmp, "initramfs.local")

    def hostpath(p):
        return os.path.abspath(p).replace("\\", "/")

    subs = {
        "@BUSYBOX@": hostpath(a.busybox),
        "@INIT@": hostpath(a.init),
        "@HERE@": here.replace("\\", "/"),
        "@DROPBEAR@": hostpath(a.dropbear) if a.dropbear else None,
        "@DROPBEARKEY@": hostpath(a.dropbearkey) if a.dropbearkey else None,
        "@AUTHKEYS@": hostpath(a.authorized_keys) if a.authorized_keys else None,
    }
    out_lines = []
    with open(a.list) as f:
        for raw in f:
            line = raw.rstrip("\n")
            if not line.strip() or line.lstrip().startswith("#"):
                out_lines.append(line)
                continue
            drop = False
            for key, val in subs.items():
                if key in line:
                    if val is None:
                        drop = True
                        break
                    line = line.replace(key, val)
            if drop:
                print("initramfs: skipping line (missing input):", raw.strip())
                continue
            out_lines.append(line)
    with open(local, "w", newline="\n") as f:
        f.write("\n".join(out_lines) + "\n")

    cpio = os.path.join(tmp, "initramfs.cpio.gz")
    n = build_cpio(local, cpio)
    print("cpio: %d bytes raw -> %d gz" % (n, os.path.getsize(cpio)))
    if a.ramdisk_out:
        with open(cpio, "rb") as src, open(a.ramdisk_out, "wb") as dst:
            dst.write(src.read())
        print("initramfs written to", a.ramdisk_out, os.path.getsize(a.ramdisk_out))

    kernel = open(a.image, "rb").read()
    dtb = patch_bootargs(open(a.dtb, "rb").read())
    ramdisk = open(cpio, "rb").read()
    img = build_bootimg_v2(kernel, ramdisk, wrap_dt_table(dtb), a.cmdline.encode())
    with open(a.out, "wb") as f:
        f.write(img)
    print("boot image: %d bytes (kernel %d, ramdisk %d, dt_table %d)" %
          (len(img), len(kernel), len(ramdisk), len(wrap_dt_table(dtb))))

    if not a.no_avb:
        avbtool = os.path.join(os.path.dirname(os.path.abspath(__file__)), "avbtool.py")
        if os.path.exists(avbtool):
            subprocess.run([sys.executable, avbtool, "add_hash_footer",
                            "--image", a.out,
                            "--partition_size", str(AVB_PARTITION_SIZE),
                            "--partition_name", "boot",
                            "--algorithm", "NONE",
                            "--salt", AVB_SALT], check=True)
            print("avb footer added, size:", os.path.getsize(a.out))
        else:
            print("WARN: avbtool.py not found, skipping AVB footer")

    print("sha256:", sha256_file(a.out))


if __name__ == "__main__":
    main()
