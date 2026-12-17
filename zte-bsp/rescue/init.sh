#!/bin/busybox sh
# ---------------------------------------------------------------------------
# DEXP C18 (Unisoc SC7731E / sp7731e_1h10) rescue /init
#
# Built from the ZTE Blade L9 SC7731E BSP kernel (a full source base for the
# same board family). This is NOT a root switch: it stays in the initramfs and
# provides a small, self-contained diagnostic system:
#   * USB serial root shell (CDC-ACM / gser on ttyGS0)
#   * USB RNDIS network, 10.55.0.1/24, DHCP + busybox telnetd (backup shell)
#   * full dmesg preserved to /dmesg-early.txt and /dmesg.txt
#   * stage markers + heartbeat in the kernel log (C18RESCUE: ...)
#   * eMMC visible as /dev/mmcblk0* and reboot via the `reboot` applet
#
# Everything we print goes to the kernel log so it is visible on the serial
# console (ttyS1), on the USB shell after `dmesg`, and wherever the bootloader
# captures the ring buffer.
# ---------------------------------------------------------------------------

/bin/busybox --install -s
export PATH=/bin:/sbin:/usr/bin:/usr/sbin
export HOME=/root

mount -t proc     proc     /proc
mount -t sysfs    sysfs    /sys
mount -t devtmpfs devtmpfs /dev 2>/dev/null || true
mkdir -p /dev/pts
mount -t devpts   devpts   /dev/pts 2>/dev/null || true
mount -t tmpfs    tmpfs    /tmp 2>/dev/null || true
mkdir -p /sys/kernel/config /sys/fs/pstore /sys/kernel/debug
mount -t configfs configfs /sys/kernel/config 2>/dev/null || true
mount -t pstore   pstore   /sys/fs/pstore 2>/dev/null || true
mount -t debugfs  debugfs  /sys/kernel/debug 2>/dev/null || true

exec >/dev/kmsg 2>&1
echo "C18RESCUE: stage=init uptime=$(cat /proc/uptime)"
echo "C18RESCUE: cmdline: $(cat /proc/cmdline)"

# Preserve the ring buffer while it is still fresh.
dmesg > /dmesg-early.txt 2>/dev/null
echo "C18RESCUE: stage=mounts-done uptime=$(cat /proc/uptime)"

# ---------------------------------------------------------------------------
# USB gadget: serial console (gser preferred, acm fallback) + RNDIS network.
# ---------------------------------------------------------------------------
G=/sys/kernel/config/usb_gadget/g1
mkdir -p "$G"
printf 0x1d6b > "$G/idVendor"
printf 0x0104 > "$G/idProduct"
printf 0x0200 > "$G/bcdUSB"
printf 0xef   > "$G/bDeviceClass"
printf 0x02   > "$G/bDeviceSubClass"
printf 0x01   > "$G/bDeviceProtocol"
mkdir -p "$G/strings/0x409" "$G/configs/c.1/strings/0x409"
printf 'DEXP'       > "$G/strings/0x409/manufacturer"
printf 'C18 rescue' > "$G/strings/0x409/product"
printf 'c18-rescue' > "$G/strings/0x409/serialnumber"
printf 'rescue'     > "$G/configs/c.1/strings/0x409/configuration"
printf 250          > "$G/configs/c.1/MaxPower"

SERFN=""
if mkdir -p "$G/functions/gser.usb0" 2>/dev/null; then SERFN=gser.usb0
elif mkdir -p "$G/functions/acm.usb0" 2>/dev/null; then SERFN=acm.usb0
fi
[ -n "$SERFN" ] && ln -sf "$G/functions/$SERFN" "$G/configs/c.1/" 2>/dev/null

NETFN=""
if mkdir -p "$G/functions/rndis.usb0" 2>/dev/null; then
    NETFN=rndis.usb0
    printf 02:00:00:c1:80:01 > "$G/functions/rndis.usb0/dev_addr"  2>/dev/null
    printf 02:00:00:c1:80:02 > "$G/functions/rndis.usb0/host_addr" 2>/dev/null
elif mkdir -p "$G/functions/ecm.usb0" 2>/dev/null; then
    NETFN=ecm.usb0
    printf 02:00:00:c1:80:01 > "$G/functions/ecm.usb0/dev_addr"  2>/dev/null
    printf 02:00:00:c1:80:02 > "$G/functions/ecm.usb0/host_addr" 2>/dev/null
fi
[ -n "$NETFN" ] && ln -sf "$G/functions/$NETFN" "$G/configs/c.1/" 2>/dev/null

i=0
while [ $i -lt 50 ] && [ -z "$(ls /sys/class/udc 2>/dev/null)" ]; do i=$((i+1)); sleep 0.1; done
UDC=$(ls /sys/class/udc 2>/dev/null | head -n 1)
echo "C18RESCUE: stage=usb ser=$SERFN net=$NETFN udc=$UDC"
if [ -n "$UDC" ]; then
    printf '%s' "$UDC" > "$G/UDC" && echo "C18RESCUE: gadget bound to $UDC"
else
    echo "C18RESCUE: WARN no UDC (USB controller did not probe)"
fi

# ---------------------------------------------------------------------------
# RNDIS network: 10.55.0.1/24 + DHCP + telnetd (backup shell)
# ---------------------------------------------------------------------------
(
    i=0
    while [ $i -lt 100 ]; do
        for IF in usb0 usb1; do
            if [ -d "/sys/class/net/$IF" ]; then
                ifconfig "$IF" 10.55.0.1 netmask 255.255.255.0 up 2>/dev/null || \
                    ip addr add 10.55.0.1/24 dev "$IF" 2>/dev/null
                ip link set "$IF" up 2>/dev/null
                echo "C18RESCUE: $IF up 10.55.0.1/24"
                printf 'start 10.55.0.2\nend 10.55.0.2\ninterface %s\nmax_leases 1\nlease_file /tmp/udhcpd.leases\noption subnet 255.255.255.0\noption lease 86400\n' "$IF" > /tmp/udhcpd.conf
                touch /tmp/udhcpd.leases
                udhcpd /tmp/udhcpd.conf 2>/dev/null || true
                telnetd -l /bin/sh -p 23 2>/dev/null && echo "C18RESCUE: telnetd on 10.55.0.1:23"
                # SSH (dropbear) - key-only, no passwords. Backup channel to USB serial.
                if [ -x /bin/dropbear ]; then
                    mkdir -p /etc/dropbear
                    [ -f /etc/dropbear/dropbear_ed25519_host_key ] || \
                        dropbearkey -t ed25519 -f /etc/dropbear/dropbear_ed25519_host_key >/dev/null 2>&1
                    if [ -s /root/.ssh/authorized_keys ]; then
                        dropbear -s -E -p 22 2>/dev/null && \
                            echo "C18RESCUE: stage=ssh dropbear (key-only) on 10.55.0.1:22"
                    else
                        echo "C18RESCUE: WARN no authorized_keys, SSH not started"
                    fi
                else
                    echo "C18RESCUE: WARN dropbear not present, SSH unavailable"
                fi
                i=999; break 2
            fi
        done
        i=$((i+1)); sleep 0.2
    done
) &

# ---------------------------------------------------------------------------
# Heartbeat + periodic dmesg snapshot
# ---------------------------------------------------------------------------
(
    n=0
    while :; do
        n=$((n+1))
        echo "C18RESCUE: heartbeat n=$n uptime=$(cat /proc/uptime)"
        dmesg > /dmesg.txt 2>/dev/null
        sleep 30
    done
) &

# ---------------------------------------------------------------------------
# USB serial root shell
# ---------------------------------------------------------------------------
(
    while :; do
        if [ -c /dev/ttyGS0 ]; then
            echo "C18RESCUE: ttyGS0 up, spawning shell"
            setsid -c sh -l <>/dev/ttyGS0 >&0 2>&1
        fi
        sleep 1
    done
) &

echo "C18RESCUE: stage=ready uptime=$(cat /proc/uptime) net=10.55.0.1/24"
exec sh -c 'while :; do sleep 3600; done'
