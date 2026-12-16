#!/bin/sh
# Build the gtelwifi boot image from a Linux v7.3.1 tree with our patches.
# Needs: arm-linux-gnueabihf-gcc, dtc, python3, a static armhf busybox.
# Usage: ./build.sh /path/to/linux
# In Docker: docker/run.sh env O=/src/kout OVERLAY=/work/kernel ./buildkit/build.sh /src/linux
# (O= in the volume: the bind-mounted project dir is case-insensitive APFS;
#  OVERLAY= is copied over the tree first, so kernel files can be edited on the host)
# LLVM=1 builds the kernel with clang/lld; EXTRA_CONFIG= adds a fragment
# (e.g. buildkit/cfi.config, which needs clang).
set -e
K=$1; HERE=$(cd "$(dirname "$0")" && pwd); ROOT=$(cd "$HERE/.." && pwd)
O=${O:-$HERE/kout}
BUSYBOX=${BUSYBOX:-/bin/busybox}
MAKE="make -C $K ARCH=arm CROSS_COMPILE=arm-linux-gnueabihf- O=$O ${LLVM:+LLVM=$LLVM}"

[ -n "$OVERLAY" ] && cp -a "$OVERLAY"/. "$K"/

# Board additions for the DEXP C18 (SC7731E): our own device tree and the
# pike2 machine / USB PHY glue. BOARD=<dts basename> switches it on.
if [ -n "$BOARD" ]; then
	cp "$ROOT"/dts/*.dts "$ROOT"/dts/*.dtsi "$K/arch/arm/boot/dts/unisoc/"
	echo "dtb-\$(CONFIG_ARCH_SPRD) += $BOARD.dtb" \
		>> "$K/arch/arm/boot/dts/unisoc/Makefile"
	cp "$ROOT"/mach-sprd/pike2.c "$ROOT"/mach-sprd/usb-phy-pike2.c \
		"$K/arch/arm/mach-sprd/"
	printf 'obj-y += pike2.o\nobj-$(CONFIG_SPRD_USB_BRINGUP) += usb-phy-pike2.o\n' \
		>> "$K/arch/arm/mach-sprd/Makefile"
fi

# rescue initramfs: SSH logins with your public key only, host key made once
if [ ! -s "$HERE/ssh/authorized_keys" ]; then
	echo "put your SSH public key into $HERE/ssh/authorized_keys" \
	     "(e.g. ~/.ssh/id_ed25519.pub); the rescue system allows key logins only" >&2
	exit 1
fi
[ -s "$HERE/ssh/dropbear_ed25519_host_key" ] ||
	dropbearkey -t ed25519 -f "$HERE/ssh/dropbear_ed25519_host_key" >/dev/null

arm-linux-gnueabihf-gcc -static -O2 -Wall -o "$HERE/fbstatus" "$HERE/init.c"
arm-linux-gnueabihf-strip "$HERE/fbstatus"
arm-linux-gnueabihf-gcc -static -O2 -Wall -o "$HERE/rngseed" "$HERE/rngseed.c"
arm-linux-gnueabihf-strip "$HERE/rngseed"
arm-linux-gnueabihf-gcc -static -O2 -Wall -o "$HERE/rebootcmd" "$HERE/rebootcmd.c"
arm-linux-gnueabihf-strip "$HERE/rebootcmd"
sed -e "s|@HERE@|$HERE|g" -e "s|@BUSYBOX@|$BUSYBOX|g" \
	"$HERE/initramfs.list" > "$HERE/initramfs.local"
# dynamically linked Debian armhf binaries plus their libraries
python3 "$HERE/libdeps.py" /usr/sbin/dropbear:/sbin/dropbear >> "$HERE/initramfs.local"
sed "s|@INITRAMFS@|$HERE/initramfs.local|" "$HERE/gtelwifi.config" > "$HERE/config.local"
[ -n "$EXTRA_CONFIG" ] && cat "$EXTRA_CONFIG" >> "$HERE/config.local"

$MAKE allnoconfig
"$K/scripts/kconfig/merge_config.sh" -m -O "$O" "$O/.config" "$HERE/config.local"
$MAKE olddefconfig
# merge_config only warns; fail if a requested option did not stick
# (the last value of an option counts, as in merge_config)
grep -E '^CONFIG_[A-Z0-9_]+=' "$HERE/config.local" |
	awk -F= '{ v[$1] = $0; if (!($1 in o)) { o[$1] = n++; k[n - 1] = $1 } }
		END { for (i = 0; i < n; i++) print v[k[i]] }' |
	grep -v '=n$' | while IFS= read -r want; do
	grep -qxF "$want" "$O/.config" || { echo "config: $want did not stick" >&2; exit 1; }
done
# zImage for the SC7730 gtelwifi (sboot decompresses it) and the raw ARM
# Image for the C18 (its LK loads the uncompressed kernel, as in stock).
$MAKE -j"$(nproc)" zImage Image dtbs
# DTB=sc7730-samsung-gtelwifi-modem.dtb OUT=gtelwifi-modem.img for the modem test image
# BOARD=sp7731e-1h10 with FORMAT=c18 packages the DEXP C18 header v2 image
python3 "$HERE/mkimage.py" --format "${FORMAT:-gtelwifi}" \
  --cmdline "${KCMDLINE:-}" \
  --zimage "$O/arch/arm/boot/zImage" \
  --image "$O/arch/arm/boot/Image" \
  --dtb "$O/arch/arm/boot/dts/unisoc/${DTB:-${BOARD:-sc7730-samsung-gtelwifi}}.dtb" \
  -o "$HERE/${OUT:-gtelwifi-mainline.img}"
