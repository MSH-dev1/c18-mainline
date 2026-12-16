#!/usr/bin/env python3
"""
Build a gzipped newc cpio from a gen_init_cpio-style file list, without root.

The kernel's own initramfs list format is small and convenient, so this reads
the same syntax:

    dir   <name> <mode> <uid> <gid>
    file  <name> <host_path> <mode> <uid> <gid>
    nod   <name> <mode> <uid> <gid> <c|b> <major> <minor>
    slink <name> <target> <mode> <uid> <gid>

It exists so the C18 vendor-kernel boot image can carry our initramfs as a real
ramdisk (mkimage.py --ramdisk) on any machine, without mknod/root and without a
kernel tree to compile usr/gen_init_cpio from.

Usage:  mkcpio.py <listfile> <output.cpio.gz>
"""
import gzip
import sys

MAGIC = b"070701"


def hdr(name, mode, uid, gid, nlink, size, major=0, minor=0, rdevmajor=0, rdevminor=0):
    fields = [0, mode, uid, gid, nlink, 0, size, major, minor, rdevmajor, rdevminor,
              len(name) + 1, 0]
    out = MAGIC + b"".join(b"%08X" % v for v in fields)
    data = name.encode() + b"\0"
    data += b"\0" * ((4 - len(data) % 4) % 4)
    return out + data


def add(out, name, mode, uid, gid, nlink, data, **kw):
    out.write(hdr(name, mode, uid, gid, nlink, len(data), **kw))
    out.write(data)
    out.write(b"\0" * ((4 - len(data) % 4) % 4))


def main():
    if len(sys.argv) != 3:
        sys.exit("usage: mkcpio.py <listfile> <output.cpio.gz>")
    lst, dst = sys.argv[1], sys.argv[2]
    entries = []
    with open(lst) as f:
        for line in f:
            line = line.strip()
            if not line or line.startswith("#"):
                continue
            parts = line.split()
            entries.append(parts)

    raw = bytearray()

    class B:
        def write(self, b):
            raw.extend(b)

    out = B()
    for p in entries:
        kind = p[0]
        if kind == "dir":
            name, mode, uid, gid = p[1], int(p[2], 8), int(p[3]), int(p[4])
            add(out, name, mode | 0o040000, uid, gid, 2, b"")
        elif kind == "file":
            name, src, mode, uid, gid = p[1], p[2], int(p[3], 8), int(p[4]), int(p[5])
            with open(src, "rb") as fh:
                add(out, name, mode | 0o100000, uid, gid, 1, fh.read())
        elif kind == "nod":
            name, mode, uid, gid = p[1], int(p[2], 8), int(p[3]), int(p[4])
            devtype, major, minor = p[5], int(p[6]), int(p[7])
            typebits = 0o020000 if devtype == "c" else 0o060000
            add(out, name, mode | typebits, uid, gid, 1, b"",
                major=major, minor=minor)
        elif kind == "slink":
            name, target, mode, uid, gid = p[1], p[2], int(p[3], 8), int(p[4]), int(p[5])
            add(out, name, mode | 0o120000, uid, gid, 1, target.encode())
        else:
            sys.exit("unknown entry: " + line)

    # trailer
    add(out, "TRAILER!!!", 0, 0, 0, 1, b"")

    with open(dst, "wb") as f, gzip.GzipFile(fileobj=f, mode="wb", mtime=0) as g:
        g.write(bytes(raw))
    print(f"{dst}: {len(raw)} bytes cpio")


if __name__ == "__main__":
    main()
