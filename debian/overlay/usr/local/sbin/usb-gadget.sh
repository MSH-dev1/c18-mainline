#!/bin/sh
# USB gadget on the OTG port: a CDC-ACM serial shell (Windows: a COM port via
# usbser.sys) plus a CDC-NCM network (tablet 10.55.0.1, host gets 10.55.0.2).
# Brings the tablet's USB up as a device even when the desktop is running, so
# there is always a way in over a plain cable.
set -e
G=/sys/kernel/config/usb_gadget/g1

case "$1" in
up)
	mountpoint -q /sys/kernel/config || mount -t configfs configfs /sys/kernel/config
	[ -e "$G" ] || mkdir -p "$G"
	cd "$G"
	echo 0x1d6b > idVendor			# Linux Foundation
	echo 0x0104 > idProduct			# Multifunction Composite Gadget
	echo 0x0200 > bcdUSB
	echo 0xef > bDeviceClass
	echo 0x02 > bDeviceSubClass
	echo 0x01 > bDeviceProtocol
	mkdir -p strings/0x409 configs/c.1/strings/0x409 \
		functions/acm.usb0 functions/ncm.usb0
	echo c18 > strings/0x409/serialnumber
	echo "DEXP" > strings/0x409/manufacturer
	echo "C18 Debian" > strings/0x409/product
	echo "ACM + NCM" > configs/c.1/strings/0x409/configuration
	echo 250 > configs/c.1/MaxPower
	echo 02:00:00:18:00:01 > functions/ncm.usb0/dev_addr
	echo 02:00:00:18:00:02 > functions/ncm.usb0/host_addr
	[ -e configs/c.1/acm.usb0 ] || ln -s functions/acm.usb0 configs/c.1/
	[ -e configs/c.1/ncm.usb0 ] || ln -s functions/ncm.usb0 configs/c.1/
	udc=$(ls /sys/class/udc 2>/dev/null | head -n 1)
	[ -n "$udc" ] && echo "$udc" > UDC
	ifname=$(cat functions/ncm.usb0/ifname 2>/dev/null || echo usb0)
	ip addr add 10.55.0.1/24 dev "$ifname" 2>/dev/null || true
	ip link set "$ifname" up || true
	;;
down)
	[ -e "$G/UDC" ] && echo "" > "$G/UDC" || true
	;;
*)
	echo "usage: $0 {up|down}" >&2
	exit 2
	;;
esac
