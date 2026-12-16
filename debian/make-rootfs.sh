#!/bin/sh
# Build a Debian armhf root filesystem for the DEXP C18 and pack it as an
# ext4 image that can be written to the tablet's `userdata` partition (or an
# SD card) with c18/write-rootfs.ps1.
#
# Designed to run on a Debian/Ubuntu host (or the project's docker image) as
# root, with: debootstrap, qemu-user-static, e2fsprogs. The GitHub workflow
# .github/workflows/build-debian.yml installs those and runs this.
#
# Why armhf + Debian bookworm: the tablet is 4x Cortex-A7 (ARMv7, VFPv3), so
# armhf is the right userland. bookworm (glibc 2.36) still runs on the vendor
# 4.4 kernel and on our mainline 7.3 kernel (glibc falls back where a syscall
# is missing: ENOSYS -> faccessat, etc.).
#
# The desktop is Xorg + fbdev + LXQt, which is light and touch-friendly, plus
# onboard (on-screen keyboard). It works on a plain /dev/fb0 and on a DRM
# fbdev emulation, so it fits both the vendor kernel and mainline.
#
# Usage:
#   sudo debian/make-rootfs.sh                 # -> debian/c18-debian-rootfs.img
#   SIZE=4G DISTRO=trixie sudo -E debian/make-rootfs.sh
#
# Environment:
#   OUT    output image path          (default: <here>/c18-debian-rootfs.img)
#   SIZE   image size, e.g. 4G        (default: 4G)
#   DISTRO Debian suite               (default: bookworm)
#   MIRROR Debian mirror              (default: http://deb.debian.org/debian)
#   KEEP   1 to keep the staging dir  (default: unset -> removed)

set -e

HERE=$(cd "$(dirname "$0")" && pwd)
DISTRO=${DISTRO:-bookworm}
MIRROR=${MIRROR:-http://deb.debian.org/debian}
OUT=${OUT:-$HERE/c18-debian-rootfs.img}
SIZE=${SIZE:-4G}
ARCH=armhf
STAGE=${STAGE:-$HERE/.stage}
ROOT=$STAGE/rootfs

if [ "$(id -u)" != 0 ]; then
	echo "run me as root (debootstrap/chroot need it)" >&2
	exit 1
fi
command -v debootstrap >/dev/null || { echo "install debootstrap" >&2; exit 1; }
command -v mkfs.ext4  >/dev/null || { echo "install e2fsprogs" >&2; exit 1; }

rm -rf "$STAGE"
mkdir -p "$STAGE" "$ROOT"

echo "==> debootstrap $DISTRO/$ARCH"
debootstrap --arch="$ARCH" --variant=minbase --foreign \
	--components=main,contrib,non-free \
	"$DISTRO" "$ROOT" "$MIRROR"

# qemu-user-static lets the second stage run inside an otherwise foreign rootfs.
QEMU=
for c in /usr/bin/qemu-arm-static /usr/libexec/qemu-binfmt/arm-binfmt-P \
	 /usr/lib/qemu/qemu-arm-static "$(command -v qemu-arm-static 2>/dev/null)"; do
	[ -n "$c" ] && [ -x "$c" ] && QEMU=$c && break
done
if [ -z "$QEMU" ]; then
	echo "qemu-arm-static not found (apt install qemu-user-static)" >&2
	exit 1
fi
cp -a "$QEMU" "$ROOT/usr/bin/qemu-arm-static"
echo "==> qemu: $QEMU"

# The second stage and package postinst scripts expect /proc, /sys and /dev;
# bind the host's in, and always unmount again (even on failure).
cleanup_mounts() {
	for m in dev/pts dev proc sys; do
		mountpoint -q "$ROOT/$m" 2>/dev/null && umount "$ROOT/$m" || true
	done
}
trap cleanup_mounts EXIT
mkdir -p "$ROOT/proc" "$ROOT/sys" "$ROOT/dev" "$ROOT/dev/pts"
mount -t proc proc "$ROOT/proc" 2>/dev/null || true
mount -t sysfs sysfs "$ROOT/sys" 2>/dev/null || true
mount --bind /dev "$ROOT/dev" 2>/dev/null || true
mount --bind /dev/pts "$ROOT/dev/pts" 2>/dev/null || true

echo "==> second stage"
chroot "$ROOT" /debootstrap/debootstrap --second-stage

# Sources: main + non-free-firmware (board firmware) + bookworm-backports later
echo "==> apt sources"
if [ "$DISTRO" = "bookworm" ]; then
	cat > "$ROOT/etc/apt/sources.list" <<EOF
deb $MIRROR $DISTRO main contrib non-free non-free-firmware
deb $MIRROR $DISTRO-updates main contrib non-free non-free-firmware
deb $MIRROR-security $DISTRO-security main contrib non-free non-free-firmware
EOF
else
	cat > "$ROOT/etc/apt/sources.list" <<EOF
deb $MIRROR $DISTRO main contrib non-free
deb $MIRROR $DISTRO-updates main contrib non-free
deb $MIRROR-security $DISTRO-security main contrib non-free
EOF
fi

echo "==> base packages"
# keep this list in sync with debian/README.md
PKGS="
	locales tzdata ca-certificates apt-utils
	console-setup keyboard-configuration
	systemd systemd-sysv busybox
	openssh-server sudo
	iproute2 net-tools ethtool wpasupplicant iw wireless-tools rfkill
	dnsmasq iputils-ping curl wget nano vim-tiny less htop
	kmod pciutils usbutils i2c-tools
	e2fsprogs dosfstools exfat-fuse f2fs-tools parted
	alsa-utils
	xserver-xorg xserver-xorg-core xserver-xorg-video-fbdev
	xserver-xorg-input-libinput xserver-xorg-input-evdev
	xinit x11-xserver-utils x11-utils
	lxqt-core openbox
	lxqt-panel pcmanfm-qt qterminal lxqt-config
	onboard matchbox-keyboard
	xinput xinput-calibrator evtest
	file-roller ark
"
# shellcheck disable=SC2086
# collapse the multi-line list to one line (newlines would split the sh -c command)
PKGS=$(echo $PKGS)
chroot "$ROOT" env DEBIAN_FRONTEND=noninteractive \
	sh -c "apt-get update && apt-get install -y --no-install-recommends $PKGS && apt-get clean"

echo "==> overlay files"
cp -a "$HERE/overlay/." "$ROOT/"

echo "==> root filesystem identity"
echo "c18-debian $(date -u +%Y-%m-%dT%H:%M:%SZ) $DISTRO/$ARCH" > "$ROOT/etc/c18-rootfs"

echo "==> network/hostname"
echo "c18" > "$ROOT/etc/hostname"
cat > "$ROOT/etc/hosts" <<EOF
127.0.0.1	localhost
127.0.1.1	c18
::1		localhost ip6-localhost ip6-loopback
EOF

echo "==> locale / timezone"
chroot "$ROOT" sh -c "echo 'en_US.UTF-8 UTF-8' >> /etc/locale.gen; locale-gen" || true
chroot "$ROOT" sh -c "update-locale LANG=en_US.UTF-8" || true

echo "==> users"
# root has no password (console autologin handles the GUI); a normal user for
# the desktop and SSH. The tablet's own people should change it.
chroot "$ROOT" sh -c "echo 'root:root' | chpasswd"
chroot "$ROOT" sh -c "id c18 >/dev/null 2>&1 || useradd -m -s /bin/bash -G sudo,audio,video,input,plugdev,netdev c18; echo 'c18:c18' | chpasswd"

# SSH access: the same key as the rescue initramfs, for root and c18.
if [ -s "$HERE/../buildkit/ssh/authorized_keys" ]; then
	mkdir -p "$ROOT/root/.ssh" "$ROOT/home/c18/.ssh"
	cp "$HERE/../buildkit/ssh/authorized_keys" "$ROOT/root/.ssh/authorized_keys"
	cp "$HERE/../buildkit/ssh/authorized_keys" "$ROOT/home/c18/.ssh/authorized_keys"
	chmod 700 "$ROOT/root/.ssh" "$ROOT/home/c18/.ssh"
	chmod 600 "$ROOT/root/.ssh/authorized_keys" "$ROOT/home/c18/.ssh/authorized_keys"
fi
chroot "$ROOT" chown -R c18:c18 /home/c18

echo "==> enable services (best effort; systemd may not be runnable in chroot)"
for unit in ssh.service NetworkManager.service; do
	chroot "$ROOT" systemctl enable "$unit" 2>/dev/null || \
		chroot "$ROOT" ln -sf "/lib/systemd/system/$unit" "/etc/systemd/system/multi-user.target.wants/$unit" 2>/dev/null || true
done

echo "==> ext4 image ($SIZE)"
# Drop the /proc, /sys, /dev bind mounts before building the image, so the host's
# kernel files never end up inside the rootfs (the EXIT trap is then a no-op).
cleanup_mounts
trap - EXIT
OUT_ABS=$(cd "$(dirname "$OUT")" && pwd)/$(basename "$OUT")
rm -f "$OUT_ABS"
truncate -s "$SIZE" "$OUT_ABS"
mkfs.ext4 -q -F -L c18rootfs -d "$ROOT" "$OUT_ABS"

# for reference, also keep a tarball (useful for SD cards / chroot debugging)
echo "==> tarball"
tar -C "$ROOT" -czf "${OUT_ABS%.img}.tar.gz" . 2>/dev/null

[ -n "$KEEP" ] || rm -rf "$STAGE"

echo
echo "ok: $OUT_ABS  ($(du -h "$OUT_ABS" | cut -f1), label c18rootfs)"
echo "write it with:  c18/write-rootfs.ps1 -Image \"$OUT_ABS\""
