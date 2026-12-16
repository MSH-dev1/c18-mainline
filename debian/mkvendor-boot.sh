#!/bin/sh
# Build the "path B" boot image: the STOCK (vendor) C18 kernel and DTB with our
# own initramfs, so the tablet's native panel, touch, eMMC and WiFi drivers are
# available to a Debian root filesystem (debian/README.md, init-c18.sh).
#
# The kernel and DTB are taken from the repo's stock/ (a copy of the tablet's
# own boot_a payload), so this does NOT build a kernel — it only packs a cpio
# ramdisk and wraps it in the Android v2 boot image the C18 bootloader expects
# (buildkit/mkimage.py).
#
# Required: python3 and a static armhf busybox (BUSYBOX=..., default /bin/busybox,
# e.g. from the Debian package busybox-static:armhf). dropbear is optional: it is
# added only if /usr/sbin/dropbear and buildkit/ssh/authorized_keys are present
# (then the cross readelf from binutils-arm-linux-gnueabihf is needed too).
#
# Usage:
#   sudo dpkg --add-architecture armhf && apt-get update \
#     && apt-get install -y --no-install-recommends busybox-static:armhf
#   debian/mkvendor-boot.sh                        # -> debian/c18-vendor-linux.img
#
# Environment:
#   BUSYBOX   static armhf busybox          (default /bin/busybox)
#   KERNEL    stock raw ARM Image           (default stock/boot_a.kernel)
#   DTB       stock embedded DTB            (default stock/boot_a_emb.dtb0)
#   OUT       output image                  (default <here>/c18-vendor-linux.img)
#   KCMDLINE  kernel command line
set -e

HERE=$(cd "$(dirname "$0")" && pwd)		# debian/
ROOT=$(cd "$HERE/.." && pwd)			# linux-c18/
BK=$(cd "$ROOT/../backup" 2>/dev/null && pwd || echo "$ROOT/../backup")	# backup/

BUSYBOX=${BUSYBOX:-/bin/busybox}
# Stock kernel + embedded DTB, kept in the repo (stock/) so CI has them; the
# read-only backup is the fallback for a local tree.
KERNEL=${KERNEL:-$ROOT/stock/boot_a.kernel}
DTB=${DTB:-$ROOT/stock/boot_a_emb.dtb0}
[ -s "$KERNEL" ] || KERNEL=$BK/dump/boot_a.kernel
[ -s "$DTB" ]    || DTB=$BK/dump/boot_a_emb.dtb0
OUT=${OUT:-$HERE/c18-vendor-linux.img}
RAMDISK=${RAMDISK:-$HERE/c18-vendor-initramfs.cpio.gz}
KCMDLINE=${KCMDLINE:-"console=ttyS1,115200n8 loglevel=7 panic=10"}

[ -x "$BUSYBOX" ] || { echo "no armhf busybox at $BUSYBOX" >&2; exit 1; }
[ -s "$KERNEL" ]  || { echo "no stock kernel at $KERNEL" >&2; exit 1; }
[ -s "$DTB" ]     || { echo "no stock DTB at $DTB" >&2; exit 1; }

# Base list: our init + busybox. Drop the dropbear/authorized_keys lines unless
# both the armhf dropbear and the key file are there.
LIST=$HERE/initramfs-c18.local
sed -e "s|@HERE@|$ROOT|g" -e "s|@BUSYBOX@|$BUSYBOX|g" \
	"$HERE/initramfs-c18.list" > "$LIST"

DROPBEAR=/usr/sbin/dropbear
if [ -x "$DROPBEAR" ] && [ -s "$ROOT/buildkit/ssh/authorized_keys" ] &&
   command -v arm-linux-gnueabihf-readelf >/dev/null 2>&1; then
	[ -s "$ROOT/buildkit/ssh/dropbear_ed25519_host_key" ] ||
		dropbearkey -t ed25519 -f "$ROOT/buildkit/ssh/dropbear_ed25519_host_key" >/dev/null
	python3 "$ROOT/buildkit/libdeps.py" "$DROPBEAR:/sbin/dropbear" >> "$LIST"
	echo "initramfs: + dropbear (rescue SSH over the NCM link)" >&2
else
	# remove the dropbear entries from the list (no binary / no key)
	grep -v 'dropbear' "$LIST" > "$LIST.tmp" && mv "$LIST.tmp" "$LIST"
	echo "initramfs: busybox only (no rescue SSH)" >&2
fi

python3 "$ROOT/buildkit/mkcpio.py" "$LIST" "$RAMDISK" >&2

python3 "$ROOT/buildkit/mkimage.py" --format c18 \
	--image "$KERNEL" --dtb "$DTB" --ramdisk "$RAMDISK" \
	--cmdline "$KCMDLINE" -o "$OUT"
echo "ok: $OUT"
