# Debian on the DEXP C18 (Unisoc SC7731E)

This directory builds a **Debian armhf root filesystem** for the C18 and packs it
as an **ext4 image** that is written to the tablet's `userdata` partition (or an
SD card). On top of it runs **Xorg + fbdev + LXQt** — light, and touch-friendly
with `libinput` (and `onboard` as the on-screen keyboard).

## Build (GitHub Actions — no Linux needed)

1. Push this tree, then **Actions → build-debian-rootfs → Run workflow**.
2. Download the `c18-debian-rootfs` artifact:
   * `c18-debian-rootfs.img.gz` — the ext4 image (gunzip it first),
   * `c18-debian-rootfs.tar.gz` — the same tree as a tarball (for an SD card or a
     `chroot`).

Locally the build is just (on any Debian/Ubuntu box with `debootstrap`,
`qemu-user-static`, `e2fsprogs`):

```sh
sudo debian/make-rootfs.sh                 # -> debian/c18-debian-rootfs.img
SIZE=4G DISTRO=trixie sudo -E debian/make-rootfs.sh
```

## Vendor-kernel boot image (the kernel that runs it)

The rootfs is useless without a kernel that finds it. The **stock C18 kernel**
already drives the panel, touch, eMMC and WiFi, so the fast path is to boot it
with our initramfs (`init-c18.sh`), which locates the `c18rootfs` partition,
mounts it and `switch_root`s into Debian.

Build that image locally on Windows (no CI, needs Python 3 only — it downloads a
static armhf busybox once):

```powershell
powershell -ExecutionPolicy Bypass -File ..\c18\build-vendor.ps1
# -> ..\c18\c18-vendor-linux.img
```

On Linux/Docker the same image is built by `debian/mkvendor-boot.sh` (needs a
static armhf busybox, e.g. `busybox-static:armhf`).

## Install on the tablet

Two writes over download mode (the tablet must be in it, USB plugged):

```powershell
# 1) our vendor-kernel boot image -> boot_a (neutralises dtbo, then resets)
powershell -ExecutionPolicy Bypass -File ..\c18\flash-image.ps1 `
  -Image ..\c18\c18-vendor-linux.img

# 2) the Debian rootfs -> userdata
powershell -ExecutionPolicy Bypass -File ..\c18\write-rootfs.ps1 `
  -Image C:\path\to\c18-debian-rootfs.img
```

Order does not matter, but the tablet only boots Debian once **both** are in
place. If `userdata` is too small or you would rather keep Android's data, write
the image to a microSD card instead — `init-c18.sh` also scans `/dev/mmcblk1p*`.

Kernel routes, for reference:

* **Vendor kernel** (stock `boot_a` kernel + the image above): sees `userdata`
  as a block device and drives the panel and touch. This is the working,
  touch-screen path.
* **Mainline kernel** (the repo's `c18-mainline.img`): has no eMMC driver yet, so
  it cannot mount the rootfs until that is ported.

## What is in the image

* Debian armhf, systemd, `openssh-server` (key login: the same key as the rescue
  initramfs in `../buildkit/ssh/authorized_keys`), user `c18` / `root`
  (password `c18` / `root` — change them).
* Xorg (fbdev + libinput/evdev), **LXQt** (`lxqt-core` + `openbox`), `onboard`,
  `matchbox-keyboard`, `xinput-calibrator`, `evtest`.
* `NetworkManager`, `wpa_supplicant`, `iw`, `rfkill` for WiFi.
* `usb-gadget.service`: CDC-ACM serial shell + CDC-NCM network (10.55.0.1) on the
  OTG port, so the tablet is always reachable over a cable.
* Autologin on `tty1` → `startx` → LXQt.

## Touch

The FT5436 (or Silead GSLx680 on the alternative board) is an evdev touchscreen;
`libinput` drives it with no configuration. The panel is portrait, so the axes
may need `TransformationMatrix` — see
`overlay/etc/X11/xorg.conf.d/20-c18-touch.conf`.

## WiFi

The C18 uses an integrated **Unisoc Marlin2** WCN, not a common chip: it needs
the vendor `sprdwl_ng` kernel module (built into the stock kernel, transport
`sipc.c`/`embedded.c`) plus its firmware from `backup/dump/wcnmodem_*.bin` and
`/vendor/etc/wcn`. Until that is ported, use the USB-gadget network for access.
See `../backup/WCN_PORT_NOTES.md`.

## Notes

* The image is `--no-install-recommends`, so it is small; add what you need with
  `apt install`.
* `errors=remount-ro` is set in `/etc/fstab`; the label is `c18rootfs`.
* `make-rootfs.sh` leaves the staging tree out of the artifact; set `KEEP=1` to
  keep it for debugging.
