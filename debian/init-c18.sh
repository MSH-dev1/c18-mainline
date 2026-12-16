#!/bin/busybox sh
# C18 init for the VENDOR-kernel boot image.
#
# The C18's own kernel already drives the panel, touch, eMMC and WiFi, so the
# fastest way to a working, touch-screen Debian is to boot that kernel with a
# tiny initramfs whose only job is:
#
#   1. bring up the USB gadget (CDC-ACM shell + CDC-NCM network) so the tablet
#      is reachable over a plain USB cable even before the desktop is up,
#   2. find the Debian root filesystem (the ext4 image labeled c18rootfs on the
#      eMMC `userdata` partition, or on an SD card), mount it, and switch_root,
#   3. if there is no rootfs, stay here as a rescue system (serial shell, dropbear).
#
# Everything printed goes to the kernel log, i.e. onto the panel (fbcon) and the
# serial console.

/bin/busybox mkdir -p /sbin /usr/bin /usr/sbin /dev /proc /sys /tmp /run /newroot
/bin/busybox --install -s
export PATH=/bin:/sbin:/usr/bin:/usr/sbin

mount -t proc proc /proc
mount -t sysfs sysfs /sys
mount -t devtmpfs devtmpfs /dev 2>/dev/null || {
	# no devtmpfs in this kernel: populate /dev with busybox mdev instead
	mount -t tmpfs tmpfs /dev
	mdev -s
}
mkdir -p /dev/pts
mount -t devpts devpts /dev/pts
mount -t configfs configfs /sys/kernel/config 2>/dev/null
mount -t debugfs debugfs /sys/kernel/debug 2>/dev/null

exec >/dev/kmsg 2>&1
echo "c18-init: userspace up, $(cat /proc/uptime)"

# ---------------------------------------------------------------------------
# USB gadget: CDC-ACM serial shell (Windows: a COM port via usbser.sys) and
# CDC-NCM network. Fixed MACs so the host keeps the same interface.
# ---------------------------------------------------------------------------
G=/sys/kernel/config/usb_gadget/g1
mkdir -p $G/strings/0x409 $G/functions/acm.usb0 $G/functions/ncm.usb0 \
	$G/configs/c.1/strings/0x409 2>/dev/null
echo 0x1d6b > $G/idVendor			# Linux Foundation
echo 0x0104 > $G/idProduct			# Multifunction Composite Gadget
echo 0x0200 > $G/bcdUSB
echo 0xef > $G/bDeviceClass
echo 0x02 > $G/bDeviceSubClass
echo 0x01 > $G/bDeviceProtocol
echo DEXP > $G/strings/0x409/manufacturer
echo "C18 Linux" > $G/strings/0x409/product
echo "c18" > $G/strings/0x409/serialnumber
echo "ACM shell + NCM" > $G/configs/c.1/strings/0x409/configuration
echo 250 > $G/configs/c.1/MaxPower
echo 02:00:00:18:00:01 > $G/functions/ncm.usb0/dev_addr
echo 02:00:00:18:00:02 > $G/functions/ncm.usb0/host_addr
ln -s $G/functions/acm.usb0 $G/configs/c.1/ 2>/dev/null
ln -s $G/functions/ncm.usb0 $G/configs/c.1/ 2>/dev/null
udc=$(ls /sys/class/udc 2>/dev/null | head -n 1)
if [ -n "$udc" ]; then
	echo "c18-init: binding gadget to UDC $udc"
	echo "$udc" > $G/UDC
else
	echo "c18-init: no UDC (USB device controller did not probe)"
fi

# ---------------------------------------------------------------------------
# Find the Debian rootfs. Prefer the partition labeled c18rootfs; fall back to
# scanning the eMMC (mmcblk0) and SD (mmcblk1) partitions for /etc/c18-rootfs.
# ---------------------------------------------------------------------------
ROOTDEV=
try_mount() {
	[ -b "$1" ] || return 1
	# Probe read-only, so a wrong candidate (an Android data partition) is
	# never written to; the one that matches is remounted read-write.
	mount -t ext4 -o ro "$1" /newroot 2>/dev/null || return 1
	if [ -f /newroot/etc/c18-rootfs ]; then
		ROOTDEV=$1
		mount -o remount,rw /newroot 2>/dev/null || true
		return 0
	fi
	umount /newroot 2>/dev/null
	return 1
}

# eMMC/SD appear asynchronously; wait for them.
for i in $(seq 1 60); do
	[ -e /dev/mmcblk0 ] && break
	sleep 0.1
done
[ -e /dev/mmcblk1 ] && sleep 0.5

if command -v blkid >/dev/null 2>&1; then
	dev=$(blkid -L c18rootfs 2>/dev/null)
	[ -n "$dev" ] && try_mount "$dev"
fi

if [ -z "$ROOTDEV" ]; then
	for d in /dev/mmcblk0p* /dev/mmcblk1p*; do
		try_mount "$d" && break
	done
fi
[ -z "$ROOTDEV" ] && try_mount /dev/mmcblk0p1

if [ -n "$ROOTDEV" ]; then
	echo "c18-init: rootfs on $ROOTDEV ($(cat /newroot/etc/c18-rootfs))"
	mount --move /dev  /newroot/dev
	mount --move /proc /newroot/proc
	mount --move /sys  /newroot/sys
	exec switch_root /newroot /sbin/init
fi

# ---------------------------------------------------------------------------
# Rescue: no Debian rootfs found. Serial shell over USB, dropbear on :22.
# ---------------------------------------------------------------------------
echo "c18-init: rescue system (no c18rootfs found)"
ip link set lo up 2>/dev/null
ifname=$(cat $G/functions/ncm.usb0/ifname 2>/dev/null)
if [ -n "$ifname" ]; then
	ip addr add 10.55.0.1/24 dev "$ifname" 2>/dev/null
	ip link set "$ifname" up 2>/dev/null
	echo "c18-init: $ifname up, 10.55.0.1/24"
fi
if [ -x /usr/sbin/dropbear ] && [ -f /etc/dropbear/dropbear_ed25519_host_key ]; then
	dropbear -r /etc/dropbear/dropbear_ed25519_host_key -s -E -P /run/dropbear.pid &&
		echo "c18-init: dropbear listening on :22"
fi
(
	while :; do
		[ -c /dev/ttyGS0 ] && setsid -c sh -l <>/dev/ttyGS0 >&0 2>&1
		sleep 1
	done
) &

while :; do sleep 3600; done
